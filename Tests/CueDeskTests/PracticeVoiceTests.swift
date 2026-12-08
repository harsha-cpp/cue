import Foundation
import Network
import XCTest
@testable import CueDesk

final class PracticeVoiceTests: XCTestCase {
    @MainActor
    func testStoppedRecordingReplacesInterimTextWithTheFinalTranscript() async throws {
        let peer = try VoicePeer(.final)
        let url = try await peer.start()
        defer { peer.stop() }
        let microphone = MockMicrophone()
        var languages: [TranscriptionLanguage] = []
        let input = PracticeVoiceInput(microphone: microphone, openSocket: { language in
            languages.append(language)
            return Self.connect(url)
        })
        defer { input.cancel() }
        XCTAssertEqual(microphone.starts, 0)
        XCTAssertNil(input.recording)

        input.start(language: .french)
        try await waitFor { input.transcript == "First sentence. Interim last sentence" }
        XCTAssertEqual(input.state, .recording)
        XCTAssertNil(input.recording)
        XCTAssertEqual(languages, [.french])

        input.stop()
        XCTAssertFalse(microphone.isCapturing)
        try await waitFor { input.recording != nil }
        XCTAssertEqual(input.recording?.text, "First sentence. Final last sentence.")
        XCTAssertEqual(input.state, .idle)
        XCTAssertTrue(input.issue.isEmpty)
    }

    @MainActor
    func testFinalizationTimeoutKeepsUsableDraft() async throws {
        let peer = try VoicePeer(.noFinal)
        let url = try await peer.start()
        defer { peer.stop() }
        let input = PracticeVoiceInput(microphone: MockMicrophone(), timing: .init(finish: .milliseconds(100)),
                                       openSocket: { _ in Self.connect(url) })
        defer { input.cancel() }
        input.start(language: .english)
        try await waitFor { input.transcript.hasSuffix("Interim last sentence") }
        input.stop()
        try await waitFor { input.recording != nil }

        XCTAssertEqual(input.recording?.text, "First sentence. Interim last sentence")
        XCTAssertEqual(input.state, .idle)
        XCTAssertTrue(input.issue.contains("timed out"))
    }

    @MainActor
    func testStoppingKeepsMultipleCommitsFromBufferedSpeech() async throws {
        let peer = try VoicePeer(.lateFinal)
        let url = try await peer.start()
        defer { peer.stop() }
        let input = PracticeVoiceInput(microphone: MockMicrophone(), openSocket: { _ in Self.connect(url) })
        defer { input.cancel() }

        input.start(language: .english)
        try await waitFor { input.transcript.hasSuffix("Interim last sentence") }
        input.stop()
        try await waitFor { input.recording != nil }

        XCTAssertEqual(input.recording?.text, "First sentence. Final last sentence. More from buffered audio.")
        XCTAssertTrue(input.issue.isEmpty)
    }

    @MainActor
    func testCancellingBeforeConnectionPreventsMicrophoneStartup() async throws {
        let microphone = MockMicrophone()
        let input = PracticeVoiceInput(microphone: microphone, openSocket: { _ in
            try await Task.sleep(for: .seconds(45))
            throw CueError("The opener should be cancelled before it returns.")
        })
        input.start(language: .english)
        XCTAssertEqual(input.state, .connecting)
        input.stop()
        try await waitFor { input.state == .idle }
        XCTAssertEqual(microphone.starts, 0)
        XCTAssertNil(input.recording)
        XCTAssertTrue(input.issue.isEmpty)
    }

    @MainActor
    func testProviderFailureKeepsTheRecognizedAnswerEditable() async throws {
        let peer = try VoicePeer(.failure)
        let url = try await peer.start()
        defer { peer.stop() }
        let microphone = MockMicrophone()
        let input = PracticeVoiceInput(microphone: microphone, openSocket: { _ in Self.connect(url) })
        defer { input.cancel() }

        input.start(language: .english)
        try await waitFor { input.recording != nil }
        XCTAssertEqual(input.recording?.text, "First sentence. Interim last sentence")
        XCTAssertFalse(microphone.isCapturing)
        XCTAssertTrue(input.issue.contains("available transcript was kept"))
        XCTAssertTrue(input.issue.contains("Transcription temporarily unavailable."))
    }

    @MainActor
    func testMicrophoneRouteChangeStopsCaptureAndPreservesTheDraft() async throws {
        let peer = try VoicePeer(.final)
        let url = try await peer.start()
        defer { peer.stop() }
        let microphone = MockMicrophone()
        var device: UInt32 = 1
        let input = PracticeVoiceInput(microphone: microphone, timing: .init(monitor: .milliseconds(10)),
                                       inputDevice: { device }, openSocket: { _ in Self.connect(url) })
        defer { input.cancel() }

        input.start(language: .english)
        try await waitFor { input.transcript.hasSuffix("Interim last sentence") }
        device = 2
        try await waitFor { input.recording != nil }
        XCTAssertFalse(microphone.isCapturing)
        XCTAssertEqual(microphone.starts, 1)
        XCTAssertEqual(input.recording?.text, "First sentence. Final last sentence.")
        XCTAssertTrue(input.issue.contains("microphone changed"))
    }

    @MainActor
    func testStalledMicrophoneKeepsItsRecognizedDraft() async throws {
        let peer = try VoicePeer(.final)
        let url = try await peer.start()
        defer { peer.stop() }
        let microphone = MockMicrophone()
        let input = PracticeVoiceInput(microphone: microphone,
                                       timing: .init(monitor: .milliseconds(10), audioGap: .milliseconds(80)),
                                       inputDevice: { 1 }, openSocket: { _ in Self.connect(url) })
        defer { input.cancel() }

        input.start(language: .english)
        try await waitFor { input.recording != nil }
        XCTAssertFalse(microphone.isCapturing)
        XCTAssertEqual(input.recording?.text, "First sentence. Final last sentence.")
        XCTAssertTrue(input.issue.contains("Audio stopped reaching transcription"))
    }

    @MainActor
    func testCancellingActiveRecordingCannotAppendToTheNextDraft() async throws {
        let peer = try VoicePeer(.final)
        let url = try await peer.start()
        defer { peer.stop() }
        let microphone = MockMicrophone()
        let input = PracticeVoiceInput(microphone: microphone, openSocket: { _ in Self.connect(url) })
        defer { input.cancel() }

        input.start(language: .english)
        try await waitFor { input.transcript.hasSuffix("Interim last sentence") }
        input.cancel()
        XCTAssertFalse(microphone.isCapturing)
        XCTAssertTrue(input.transcript.isEmpty)
        XCTAssertNil(input.recording)

        input.start(language: .english)
        try await waitFor { input.transcript.hasSuffix("Interim last sentence") }
        input.stop()
        try await waitFor { input.recording != nil }
        XCTAssertEqual(microphone.starts, 2)
        XCTAssertEqual(input.recording?.text, "First sentence. Final last sentence.")
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CueError("The mock voice input did not reach the expected state.")
    }

    private static func connect(_ url: URL) -> URLSessionWebSocketTask {
        let socket = URLSession.shared.webSocketTask(with: url)
        socket.resume()
        return socket
    }
}

@MainActor
private final class MockMicrophone: CandidateAudioCapturing {
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private(set) var starts = 0
    var isCapturing: Bool { continuation != nil }

    func start() async throws -> AsyncThrowingStream<Data, Error> {
        starts += 1
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        self.continuation = continuation
        continuation.yield(Data(repeating: 1, count: AudioPacket.packetSize))
        return stream
    }

    func stop() {
        continuation?.finish()
        continuation = nil
    }
}

private final class VoicePeer: @unchecked Sendable {
    enum Reply { case final, lateFinal, noFinal, failure }
    private let reply: Reply
    private let listener: NWListener
    private let queue = DispatchQueue(label: "CueDesk.tests.practiceVoice")
    // Listener and connection callbacks share this serial queue.
    private var connection: NWConnection?
    private var started = false

    init(_ reply: Reply) throws {
        self.reply = reply
        let settings = NWParameters.tcp
        settings.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        settings.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        listener = try NWListener(using: settings)
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [self] state in
                guard !started else { return }
                switch state {
                case .ready:
                    started = true
                    guard let port = listener.port, let url = URL(string: "ws://127.0.0.1:\(port.rawValue)") else {
                        continuation.resume(throwing: CueError("The mock voice listener has no address."))
                        return
                    }
                    continuation.resume(returning: url)
                case .failed(let error):
                    started = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [self] peer in
                connection = peer
                peer.start(queue: queue)
                send(["message_type": "session_started"], to: peer)
                receive(peer, sentPartial: false)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [self] in
            listener.cancel()
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            connection?.cancel()
            connection = nil
        }
    }

    private func receive(_ peer: NWConnection, sentPartial: Bool) {
        peer.receiveMessage { [self] data, _, _, error in
            guard error == nil, let data,
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  event["message_type"] as? String == "input_audio_chunk",
                  let audio = event["audio_base_64"] as? String,
                  let chunk = Data(base64Encoded: audio), chunk.count == AudioPacket.packetSize else { return }
            if event["commit"] as? Bool == true {
                guard reply == .final || reply == .lateFinal, chunk.allSatisfy({ $0 == 0 }) else { return }
                send(["message_type": "committed_transcript", "text": "Final last sentence."], to: peer)
                if reply == .lateFinal {
                    queue.asyncAfter(deadline: .now() + .milliseconds(40)) { [self] in
                        send(["message_type": "committed_transcript", "text": "More from buffered audio."], to: peer)
                    }
                }
                return
            }
            if !sentPartial {
                send(["message_type": "committed_transcript", "text": "First sentence."], to: peer)
                send(["message_type": "partial_transcript", "text": "Interim last sentence"], to: peer)
                if reply == .failure {
                    send(["message_type": "error", "error": "Transcription temporarily unavailable.",
                          "code": "unavailable"], to: peer)
                    return
                }
            }
            receive(peer, sentPartial: true)
        }
    }

    private func send(_ event: [String: String], to connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "voice", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: try? JSONSerialization.data(withJSONObject: event), contentContext: context,
                        isComplete: true, completion: .idempotent)
    }
}
