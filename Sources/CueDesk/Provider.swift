import Foundation

struct ProviderFailure: LocalizedError {
    let message: String
    let retryable: Bool
    let retryAfter: Duration?

    init?(event: [String: Any]) {
        guard let message = event["error"] as? String else { return nil }
        self.message = message
        switch event["code"] as? String {
        case "configuration", "authentication", "quota", "provider_error": retryable = false
        default: retryable = true
        }
        if let milliseconds = event["retry_after_ms"] as? Int, milliseconds > 0 {
            retryAfter = .milliseconds(milliseconds)
        } else {
            retryAfter = nil
        }
    }

    var errorDescription: String? { message }
}

enum SessionWire {
    static func send(_ object: [String: Any], to socket: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }
    static func receive(_ socket: URLSessionWebSocketTask) async throws -> [String: Any] {
        let message = try await socket.receive()
        let data: Data
        switch message {
        case .data(let d): data = d
        case .string(let s): data = Data(s.utf8)
        @unknown default: throw CueError("Unknown WebSocket message.")
        }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

// One prompt per turn. Main-actor state and a socket generation keep late events
// from a canceled connection out of the current answer.
@MainActor final class AnswerChannel {
    struct Timing {
        var connection: Duration = .seconds(16)
        var firstText: Duration = .seconds(14)
        var idle: Duration = .seconds(10)
        var total: Duration = .seconds(45)
        var delivery: Duration = .milliseconds(45)
    }

    private struct Request {
        var pendingPrompt: String?
        let ends: ContinuousClock.Instant
        let id = UUID().uuidString.lowercased()
        var dispatched: Bool { pendingPrompt == nil }
        var retried = false
        var streamID: String?
        var streamEvent: Int?
    }

    private let openSocket: () async throws -> URLSessionWebSocketTask
    private let timing: Timing
    var text: (String, Bool) -> Void = { _, _ in }
    var failed: (String) -> Void = { _ in }

    private var socket: URLSessionWebSocketTask?
    private var listener: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var totalDeadline: Task<Void, Never>?
    private var delivery: Task<Void, Never>?
    private var version = UUID()
    private var ready = false
    private var request: Request?
    private var lastResponseEvent = 0
    private var completedTurns = 0
    private var activeText = ""
    private var activeBytes = 0
    private var lastDelivery: ContinuousClock.Instant?
    private static let replyLimit = 80_000

    init(timing: Timing = Timing(),
         openSocket: (() async throws -> URLSessionWebSocketTask)? = nil) {
        self.timing = timing
        self.openSocket = openSocket ?? { try await LocalBackend.shared.socket("answers") }
    }

    func close() {
        version = UUID()
        listener?.cancel()
        listener = nil
        clearTurn()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        ready = false
        lastResponseEvent = 0
        completedTurns = 0
    }

    func warm() {
        guard listener == nil else { return }
        let token = version
        armDeadline(timing.connection, message: "The answer service did not connect. Try again.")
        listener = Task { [weak self, openSocket] in
            do {
                let connection = try await openSocket()
                guard self?.version == token, !Task.isCancelled else { connection.cancel(); return }
                self?.socket = connection
                try await SessionWire.send(["type": "conversation_initiation_client_data"], to: connection)
                while !Task.isCancelled {
                    let event = try await SessionWire.receive(connection)
                    guard let self, version == token else { return }
                    try await receive(event, on: connection)
                }
            } catch {
                self?.transportFailed(error, token: token)
            }
        }
    }

    func ask(_ prompt: String) {
        // The app supplies its own bounded turn history. Periodically rotate the
        // provider's conversation so repeated context does not pile up there.
        if request != nil || completedTurns >= 6 { close() }
        request = Request(pendingPrompt: prompt, ends: ContinuousClock.now.advanced(by: timing.total))
        warm()
        armTotalDeadline()

        let token = version
        Task { [weak self] in
            guard let self, version == token else { return }
            do { try await flush() }
            catch { transportFailed(error, token: token) }
        }
    }

    private func flush() async throws {
        guard ready, let current = request, let prompt = current.pendingPrompt, let socket else { return }
        // Once send starts, delivery is ambiguous on network error. Leave any
        // retry to the caller so one prompt cannot be sent twice invisibly.
        request?.pendingPrompt = nil
        armDeadline(timing.firstText, message: "The answer service did not start a response. Try again.")
        try await SessionWire.send(["type": "user_message", "id": current.id, "text": prompt], to: socket)
    }

    private func receive(_ event: [String: Any], on connection: URLSessionWebSocketTask) async throws {
        switch event["type"] as? String {
        case "conversation_initiation_metadata" where !ready:
            deadline?.cancel()
            ready = true
            try await flush()
        case "ping":
            if let ping = event["ping_event"] as? [String: Any], let id = ping["event_id"] {
                try await SessionWire.send(["type": "pong", "event_id": id], to: connection)
            }
        case "agent_chat_response_part":
            if let part = event["text_response_part"] as? [String: Any] { receivePart(part) }
        case "agent_response":
            if let final = event["agent_response_event"] as? [String: Any] { receiveFinal(final) }
        case "error":
            if let error = ProviderFailure(event: event) { throw error }
            throw CueError("The answer service is unavailable. Try again.")
        case "client_error":
            throw CueError("The answer service could not process this request. Try again.")
        default: break
        }
    }

    private func receivePart(_ part: [String: Any]) {
        guard let current = request, current.dispatched,
              let event = part["event_id"] as? Int, event > 0,
              let id = part["response_id"] as? String,
              part["type"] as? String == "delta", let delta = part["text"] as? String, !delta.isEmpty else { return }
        let origins = part["in_response_to_ids"] as? [String]
        if let origins, !origins.contains(current.id) { return }
        if let streamID = current.streamID {
            guard streamID == id, current.streamEvent == event else { return }
        } else {
            // Realtime Agents omit the request ID on ordinary deltas. Event zero
            // is a greeting; the next turn can be displayed tentatively until
            // the final event confirms which user message produced it.
            guard origins != nil || isNext(event) else { return }
            request?.streamID = id
            request?.streamEvent = event
        }
        activeBytes += delta.utf8.count
        guard activeBytes <= Self.replyLimit else {
            abort("The answer was too large. Try again with a shorter question.")
            return
        }
        activeText += delta
        armDeadline(timing.idle, message: "The answer stream stopped. Try again to finish it.")
        publishDelta()
    }

    private func publishDelta() {
        let now = ContinuousClock.now
        if let earliest = lastDelivery?.advanced(by: timing.delivery), earliest > now {
            guard delivery == nil else { return }
            let token = version
            delivery = Task { [weak self] in
                try? await Task.sleep(until: earliest, clock: .continuous)
                guard !Task.isCancelled, let self, version == token else { return }
                delivery = nil
                publishDelta()
            }
        } else {
            delivery?.cancel()
            delivery = nil
            lastDelivery = now
            text(activeText, false)
        }
    }

    private func receiveFinal(_ final: [String: Any]) {
        let event = final["event_id"] as? Int
        let origins = final["in_response_to_ids"] as? [String] ?? []
        guard let current = request, current.dispatched, origins.contains(current.id) else {
            if let event, isNext(event) { lastResponseEvent = event }
            if let streamID = request?.streamID, streamID == final["response_id"] as? String {
                request?.streamID = nil
                request?.streamEvent = nil
                resetDisplayBuffer()
                armDeadline(timing.firstText, message: "The answer service did not return a response to this question. Try again.")
                text("", false)
            }
            return
        }

        if let event, event > lastResponseEvent { lastResponseEvent = event }
        guard let answer = final["agent_response"] as? String, answer.utf8.count <= Self.replyLimit,
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            abort("The answer service returned an empty or incomplete reply. Try again.")
            return
        }
        completedTurns += 1
        clearTurn()
        text(answer, true)
    }

    private func isNext(_ event: Int) -> Bool {
        event > lastResponseEvent && event - lastResponseEvent == 1
    }

    private func armDeadline(_ span: Duration, message: String) {
        deadline?.cancel()
        let token = version
        deadline = Task { [weak self] in
            try? await Task.sleep(for: span)
            guard !Task.isCancelled, let self, version == token else { return }
            abort(message)
        }
    }

    private func armTotalDeadline() {
        guard let ends = request?.ends else { return }
        let token = version
        totalDeadline = Task { [weak self] in
            try? await Task.sleep(until: ends, clock: .continuous)
            guard !Task.isCancelled, let self, version == token else { return }
            abort("The answer service ran out of time. Try again.")
        }
    }

    private func transportFailed(_ error: Error, token: UUID) {
        guard version == token else { return }
        let transient: Bool
        let retryAfter = (error as? ProviderFailure)?.retryAfter ?? .zero
        if let failure = error as? ProviderFailure {
            transient = failure.retryable
        } else if let code = (error as? URLError)?.code {
            transient = [.cannotConnectToHost, .networkConnectionLost, .timedOut, .notConnectedToInternet, .resourceUnavailable].contains(code)
        } else {
            transient = false
        }
        if var current = request, !current.dispatched, !current.retried, transient,
           ContinuousClock.now.advanced(by: retryAfter) < current.ends {
            close()
            current.retried = true
            request = current
            armTotalDeadline()
            let retryVersion = version
            listener = Task { [weak self] in
                try? await Task.sleep(for: retryAfter)
                guard let self, !Task.isCancelled, version == retryVersion else { return }
                listener = nil
                warm()
            }
        } else {
            abort(error.localizedDescription)
        }
    }

    private func abort(_ detail: String) {
        let report = request != nil
        close()
        if report { failed(detail) }
    }

    private func clearTurn() {
        request = nil
        deadline?.cancel()
        deadline = nil
        totalDeadline?.cancel()
        totalDeadline = nil
        resetDisplayBuffer()
    }

    private func resetDisplayBuffer() {
        delivery?.cancel()
        delivery = nil
        lastDelivery = nil
        activeText = ""
        activeBytes = 0
    }
}
