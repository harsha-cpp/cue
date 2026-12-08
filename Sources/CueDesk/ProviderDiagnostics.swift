import Foundation

enum ProviderCheck: String, CaseIterable, Identifiable, Sendable {
    case transcription, answers, sampleAnswer

    var id: Self { self }
    var route: String { self == .sampleAnswer ? Self.answers.rawValue : rawValue }
    var title: String {
        switch self {
        case .transcription: "Transcription"
        case .answers: "Answers"
        case .sampleAnswer: "Sample answer"
        }
    }

    func verify(timeout: Duration = .seconds(19),
                open: @Sendable (Self) async throws -> URLSessionWebSocketTask) async throws {
        let socket = try await open(self)
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { socket.cancel() }
        }
        defer {
            deadline.cancel()
            socket.cancel(with: .goingAway, reason: nil)
        }

        try await withTaskCancellationHandler {
            var sampleID: String?
            if self != .transcription {
                try await SessionWire.send(["type": "conversation_initiation_client_data"], to: socket)
            }
            while true {
                try Task.checkCancellation()
                let event = try await SessionWire.receive(socket)
                if let failure = ProviderFailure(event: event) { throw failure }
                switch self {
                case .transcription where event["message_type"] as? String == "session_started":
                    return
                case .answers where event["type"] as? String == "conversation_initiation_metadata":
                    return
                case .sampleAnswer where event["type"] as? String == "conversation_initiation_metadata":
                    guard sampleID == nil else { continue }
                    let id = UUID().uuidString.lowercased()
                    sampleID = id
                    try await SessionWire.send([
                        "type": "user_message", "id": id,
                        "text": "This is a connection test. Reply with the word Ready.",
                    ], to: socket)
                case .sampleAnswer where event["type"] as? String == "agent_response":
                    guard let sampleID, let result = event["agent_response_event"] as? [String: Any],
                          let origins = result["in_response_to_ids"] as? [String], origins.contains(sampleID),
                          let answer = result["agent_response"] as? String,
                          !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    return
                case .answers where event["type"] as? String == "ping",
                     .sampleAnswer where event["type"] as? String == "ping":
                    if let ping = event["ping_event"] as? [String: Any], let id = ping["event_id"] {
                        try await SessionWire.send(["type": "pong", "event_id": id], to: socket)
                    }
                case .sampleAnswer where event["type"] as? String == "client_error":
                    throw CueError("The agent rejected the sample prompt. Check that it supports text-only conversations.")
                default:
                    continue
                }
            }
        } onCancel: {
            socket.cancel()
        }
    }
}
