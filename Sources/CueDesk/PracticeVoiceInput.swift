import Combine
import Foundation

extension Notification.Name {
    static let stopPracticeVoiceInput = Notification.Name("CueDesk.stopPracticeVoiceInput")
}

/// A microphone connection scoped to one draft in a mock interview.
@MainActor
final class PracticeVoiceInput: ObservableObject {
    enum State {
        case idle, connecting, recording, finishing
    }

    struct Recording: Equatable {
        let id: UUID
        let text: String
    }

    struct Timing {
        var connect: Duration = .seconds(20)
        var record: Duration = .seconds(180)
        var finish: Duration = .seconds(3)
        var settle: Duration = .milliseconds(180)
        var monitor: Duration = .seconds(1)
        var audioGap: Duration = .seconds(4)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var transcript = ""
    @Published private(set) var recording: Recording?
    @Published private(set) var issue = ""

    var isActive: Bool { state != .idle }

    private let microphone: CandidateAudioCapturing
    private let inputDevice: () -> UInt32
    private let openSocket: (TranscriptionLanguage) async throws -> URLSessionWebSocketTask
    private let timing: Timing
    private var generation = UUID()
    private var socket: URLSessionWebSocketTask?
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var settle: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var lastAudioPacket = ContinuousClock.now
    private var committed = ""
    private var partial = ""
    private var sentCommit = false
    private var stopIssue: String?

    init(microphone: CandidateAudioCapturing? = nil, timing: Timing = .init(),
         inputDevice: (() -> UInt32)? = nil,
         openSocket: ((TranscriptionLanguage) async throws -> URLSessionWebSocketTask)? = nil) {
        self.microphone = microphone ?? MicrophoneCapture()
        self.timing = timing
        self.inputDevice = inputDevice ?? { AudioDevices.input }
        self.openSocket = openSocket ?? { try await LocalBackend.shared.socket("transcription", language: $0) }
    }

    func start(language: TranscriptionLanguage) {
        guard state == .idle else { return }
        recording = nil
        issue = ""
        state = .connecting
        let token = generation
        setDeadline(timing.connect, token: token) { input in
            input.complete(issue: "Voice input did not connect. Check microphone access and the transcription service.")
        }

        reader = Task { [weak self, openSocket] in
            do {
                let connection = try await openSocket(language)
                guard self?.generation == token, !Task.isCancelled else {
                    connection.cancel(with: .goingAway, reason: nil)
                    return
                }
                self?.socket = connection

                while !Task.isCancelled {
                    let event = try await SessionWire.receive(connection)
                    guard let self, generation == token else { return }
                    try await receive(event, from: connection, token: token)
                }
            } catch {
                self?.fail(error, token: token)
            }
        }
    }

    func stop() { stop(issue: nil) }

    private func stop(issue: String?) {
        switch state {
        case .connecting:
            cancel()
        case .recording:
            state = .finishing
            stopIssue = issue
            monitor?.cancel()
            microphone.stop()
            let token = generation
            setDeadline(timing.finish, token: token) { input in
                let timeout = input.transcript.isEmpty ? nil : "The final transcript timed out. Check the captured text before submitting."
                input.complete(issue: input.stopIssue ?? timeout)
            }
        case .idle, .finishing:
            break
        }
    }

    func cancel() {
        closeConnection()
        recording = nil
        issue = ""
    }

    private func receive(_ event: [String: Any], from connection: URLSessionWebSocketTask, token: UUID) async throws {
        switch event["message_type"] as? String {
        case "session_started" where state == .connecting:
            let packets = try await microphone.start()
            guard generation == token, !Task.isCancelled else { return }
            state = .recording
            setDeadline(timing.record, token: token) { input in input.stop() }
            lastAudioPacket = .now
            monitorRecording(token: token)
            startWriting(packets, to: connection, token: token)
        case "partial_transcript" where state == .recording || state == .finishing:
            if let text = transcriptText(event), !text.isEmpty {
                settle?.cancel()
                partial = text
                updateTranscript()
            }
        case "committed_transcript" where state == .recording || state == .finishing:
            if let text = transcriptText(event), !text.isEmpty {
                committed = combine(committed, text)
                partial = ""
                updateTranscript()
            }
            if state == .finishing, sentCommit {
                finishAfterCommits(token: token)
            }
        default:
            if let error = ProviderFailure(event: event) { throw error }
        }
    }

    private func finishAfterCommits(token: UUID) {
        // A VAD commit from buffered audio can arrive just before the final manual commit.
        settle?.cancel()
        settle = Task { [weak self, timing] in
            try? await Task.sleep(for: timing.settle)
            guard let self, generation == token, !Task.isCancelled else { return }
            let message = partial.isEmpty ? nil : "The available transcript was kept. Check the captured text before submitting."
            complete(issue: stopIssue ?? message)
        }
    }

    private func startWriting(_ packets: AsyncThrowingStream<Data, Error>, to connection: URLSessionWebSocketTask, token: UUID) {
        writer = Task { [weak self] in
            do {
                try await AudioPacket.transmit(packets, to: connection, shouldSend: { [weak self] _ in
                    guard let self, generation == token else { return false }
                    lastAudioPacket = .now
                    return true
                })
                guard let self, generation == token, !Task.isCancelled else { return }
                guard state == .finishing else {
                    complete(issue: "The microphone stopped sending audio.")
                    return
                }

                // Flush the last phrase after the microphone stream and its queued packets end.
                sentCommit = true
                let silence = Data(count: AudioPacket.packetSize)
                try await SessionWire.send([
                    "message_type": "input_audio_chunk",
                    "sample_rate": AudioPacket.sampleRate,
                    "audio_base_64": silence.base64EncodedString(),
                    "commit": true
                ], to: connection)
            } catch {
                self?.fail(error, token: token)
            }
        }
    }

    private func monitorRecording(token: UUID) {
        let route = inputDevice()
        monitor = Task { [weak self, timing] in
            while !Task.isCancelled {
                try? await Task.sleep(for: timing.monitor)
                guard let self, !Task.isCancelled, generation == token, state == .recording else { return }
                if route != inputDevice() {
                    stop(issue: "The microphone changed. Start a new recording to continue.")
                    return
                }
                if lastAudioPacket.duration(to: .now) >= timing.audioGap {
                    stop(issue: "Audio stopped reaching transcription. Start a new recording to continue.")
                    return
                }
            }
        }
    }

    private func transcriptText(_ event: [String: Any]) -> String? {
        guard let text = event["text"] as? String else { return nil }
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8_000))
    }

    private func combine(_ first: String, _ second: String) -> String {
        String([first, second].filter { !$0.isEmpty }.joined(separator: " ").prefix(8_000))
    }

    private func updateTranscript() {
        transcript = combine(committed, partial)
    }

    private func fail(_ error: Error, token: UUID) {
        guard generation == token, !Task.isCancelled else { return }
        let prefix = transcript.isEmpty ? "Voice input stopped." : "Voice input stopped. The available transcript was kept."
        complete(issue: "\(prefix) \(error.localizedDescription)")
    }

    private func complete(issue: String? = nil) {
        let text = transcript
        let token = generation
        closeConnection()
        if text.isEmpty {
            self.issue = issue ?? "No speech was transcribed. Record again or type your answer."
        } else {
            recording = Recording(id: token, text: text)
            self.issue = issue ?? ""
        }
    }

    private func closeConnection() {
        generation = UUID()
        reader?.cancel()
        reader = nil
        writer?.cancel()
        writer = nil
        deadline?.cancel()
        deadline = nil
        settle?.cancel()
        settle = nil
        monitor?.cancel()
        monitor = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        microphone.stop()
        committed = ""
        partial = ""
        transcript = ""
        sentCommit = false
        stopIssue = nil
        state = .idle
    }

    private func setDeadline(_ duration: Duration, token: UUID, onTimeout: @escaping @MainActor (PracticeVoiceInput) -> Void) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, generation == token, !Task.isCancelled else { return }
            onTimeout(self)
        }
    }
}
