import AVFoundation
import Foundation

struct AudioPacket {
    static let sampleRate = 16_000
    static let packetSize = sampleRate / 10 * MemoryLayout<Int16>.size
    let data: Data

    var samples: Int { data.count / MemoryLayout<Int16>.size }

    func measure() -> (level: Double, audible: Bool) {
        data.withUnsafeBytes { bytes in
            var peak = 0
            var squares = 0.0
            var count = 0
            for offset in stride(from: 0, to: bytes.count - 1, by: 16) {
                let sample = Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)))
                peak = max(peak, abs(sample))
                squares += Double(sample * sample)
                count += 1
            }
            guard count > 0 else { return (0, false) }
            return (min(1, Double(peak) / 9000), squares / Double(count) >= 150 * 150)
        }
    }

    static func transmit(_ chunks: AsyncThrowingStream<Data, Error>, to socket: URLSessionWebSocketTask,
                         shouldSend: (@MainActor @Sendable (AudioPacket) -> Bool)? = nil) async throws {
        var packetizer = AudioPacketizer()
        for try await chunk in chunks {
            try Task.checkCancellation()
            for data in packetizer.append(chunk) {
                if try await !send(data) { return }
            }
        }
        if let tail = packetizer.finish() {
            _ = try await send(tail)
        }

        func send(_ data: Data) async throws -> Bool {
            try Task.checkCancellation()
            if let shouldSend, await !shouldSend(AudioPacket(data: data)) { return false }
            try Task.checkCancellation()
            // Base64 uses only JSON-safe characters. Avoid a dictionary encode and string copy per packet.
            let message = #"{"message_type":"input_audio_chunk","sample_rate":\#(sampleRate),"audio_base_64":"\#(data.base64EncodedString())"}"#
            try await socket.send(.string(message))
            return true
        }
    }
}

/// Core Audio has variable callback sizes. A fixed packet duration gives the queue a known latency bound.
struct AudioPacketizer {
    private var pending = Data()

    mutating func append(_ chunk: Data) -> [Data] {
        let packetSize = AudioPacket.packetSize
        if pending.isEmpty, chunk.count == packetSize { return [chunk] }
        var packets: [Data] = []
        var offset = chunk.startIndex
        while offset < chunk.endIndex {
            let size = min(chunk.endIndex - offset, packetSize - pending.count)
            pending.append(contentsOf: chunk[offset..<(offset + size)])
            offset += size
            if pending.count == packetSize {
                packets.append(pending)
                pending = Data()
            }
        }
        return packets
    }

    mutating func finish() -> Data? {
        defer { pending = Data() }
        let aligned = pending.count - pending.count % MemoryLayout<Int16>.size
        return aligned > 0 ? pending.prefix(aligned) : nil
    }
}

enum TranscriptionVocabulary {
    static func keyterms(_ value: String) -> [String] {
        var terms: [String] = []
        var seen = Set<String>()
        var characterCount = 0
        for item in value.split(whereSeparator: { $0.isNewline || $0 == "," }) {
            let term = item.trimmingCharacters(in: .whitespaces)
            let count = term.unicodeScalars.count
            guard !term.isEmpty, count <= 70, characterCount + count <= 600,
                  seen.insert(term.lowercased()).inserted else { continue }
            terms.append(term)
            characterCount += count
            if terms.count == 30 { break }
        }
        return terms
    }
}

/// Converts the native capture format to the PCM format used by the transcription service.
/// Each capture callback owns its own converter and uses it from only that audio callback.
final class PCMConverter {
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private var outputBuffer: AVAudioPCMBuffer?

    init(input: AVAudioFormat) throws {
        guard input.sampleRate > 0, input.channelCount > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(AudioPacket.sampleRate),
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output) else {
            throw CueError("Unsupported audio input format.")
        }
        self.outputFormat = output
        self.converter = converter
    }

    func convert(_ input: AVAudioPCMBuffer) throws -> Data? {
        guard input.frameLength > 0 else { return nil }
        let frames = AVAudioFrameCount(ceil(Double(input.frameLength) * outputFormat.sampleRate / input.format.sampleRate) + 32)
        if outputBuffer.map({ $0.frameCapacity < frames }) ?? true {
            outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: frames)
        }
        guard let output = outputBuffer else {
            throw CueError("Could not allocate an audio packet.")
        }
        output.frameLength = 0
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return input
        }
        if status == .error { throw error ?? CueError("Audio conversion failed.") as NSError }
        guard let samples = output.int16ChannelData?[0], output.frameLength > 0 else { return nil }
        return Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }
}

/// Called only by one serial audio source callback. Finishing the continuation is thread-safe.
final class LivePCMSource: @unchecked Sendable {
    private static let maxQueuedPackets = 8
    let stream: AsyncThrowingStream<Data, Error>
    private let sink: AsyncThrowingStream<Data, Error>.Continuation
    private let converter: PCMConverter
    private let overflow: CueError
    private var packetizer = AudioPacketizer()
    private var failed = false

    init(format: AVAudioFormat, overflow: String) throws {
        converter = try PCMConverter(input: format)
        (stream, sink) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingOldest(Self.maxQueuedPackets))
        self.overflow = CueError(overflow)
    }

    func submit(_ buffer: AVAudioPCMBuffer) {
        guard !failed else { return }
        do {
            guard let data = try converter.convert(buffer) else { return }
            for packet in packetizer.append(data) {
                switch sink.yield(packet) {
                case .enqueued: break
                case .dropped:
                    failed = true
                    sink.finish(throwing: overflow)
                    return
                case .terminated:
                    failed = true
                    return
                @unknown default: return
                }
            }
        } catch {
            failed = true
            sink.finish(throwing: error)
        }
    }

    func finish() { sink.finish() }
}

@MainActor protocol CandidateAudioCapturing {
    func start() async throws -> AsyncThrowingStream<Data, Error>
    func stop()
}

@MainActor final class MicrophoneCapture: CandidateAudioCapturing {
    private var engine: AVAudioEngine?
    private var source: LivePCMSource?

    func start() async throws -> AsyncThrowingStream<Data, Error> {
        let microphoneUsage = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription")
        guard microphoneUsage != nil else { throw CueError("Open the bundled CueDesk app to use the microphone.") }
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .audio)
        default: allowed = false
        }
        try Task.checkCancellation()
        guard allowed else { throw CueError("Microphone access is off. Check System Settings → Privacy & Security → Microphone.") }
        stop()

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else {
            throw CueError("No active microphone input is available.")
        }
        let format = input.outputFormat(forBus: 0)
        let source = try LivePCMSource(format: format, overflow: "Microphone transcription could not keep up.")
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            source.submit(buffer)
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            source.finish()
            throw error
        }
        self.engine = engine
        self.source = source
        return source.stream
    }

    func stop() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        source?.finish()
        source = nil
        engine = nil
    }
}
