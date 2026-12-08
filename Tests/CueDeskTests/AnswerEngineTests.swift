import Foundation
import Network
import XCTest
@testable import CueDesk

final class AnswerEngineTests: XCTestCase {
    func testPromptRanksContextAndSeparatesCandidateEvidence() {
        let resume = Attachment(name: "Resume", text:
            String(repeating: "Background in office administration and scheduling.\n", count: 300)
                + "Resolved a Redis failover incident and restored service in 20 minutes.\n"
                + "Wrote the failover runbook for later on-call rotations.")
        let unrelated = InterviewStory(title: "New-hire training", action: "Built a training checklist", result: "Presented the training")
        let relevant = InterviewStory(title: "Redis outage", action: "Switched replicas after checking health", result: "Recovered the checkout service")
        let context = InterviewContext(stories: [unrelated, relevant], scratchpad: "private implementation scratchpad")
        let history = [
            AnswerCard(question: "What do you like about macOS?", answer: "Irrelevant earlier AI draft", round: .technical),
            AnswerCard(question: "How did you handle the Redis incident?", answer: "Earlier model suggestion", round: .hr)
        ]
        let prompt = Interview.prompt(question: "What about your decision during that incident?", round: .hr,
                                      history: history, resume: resume,
                                      job: Attachment(name: "JD", text: "Required experience: Kubernetes."),
                                      context: context,
                                      candidateTranscript: ["I checked replica health before the rollout."])
        XCTAssertTrue(prompt.contains("Resolved a Redis failover incident and restored service in 20 minutes."))
        XCTAssertTrue(prompt.contains("Recovered the checkout service"))
        XCTAssertTrue(prompt.contains("<candidate_speech>\nI checked replica health"))
        XCTAssertTrue(prompt.contains("Prior AI suggestion: Earlier model suggestion"))
        XCTAssertTrue(prompt.contains("Keep team actions"))
        XCTAssertTrue(prompt.contains("short verbatim excerpt"))
        XCTAssertFalse(prompt.contains("New-hire training"))
        XCTAssertFalse(prompt.contains("private implementation scratchpad"))
        XCTAssertLessThan(prompt.count, 5_000)
    }

    func testStandaloneTechnicalAnswerOmitsUnrelatedTurns() {
        let prompt = Interview.prompt(question: "Compare a hash join and a merge join.", round: .technical,
                                      history: [AnswerCard(question: "What motivated you to change industries?",
                                                           answer: "Earlier unrelated HR suggestion", round: .hr)],
                                      resume: .init(), job: .init(),
                                      context: InterviewContext(scratchpad: "orders(customer_id, amount)", sqlDialect: "PostgreSQL"))
        XCTAssertTrue(prompt.contains("Preferred SQL dialect: PostgreSQL"))
        XCTAssertTrue(prompt.contains("orders(customer_id, amount)"))
        XCTAssertFalse(prompt.contains("Earlier unrelated HR suggestion"))
        XCTAssertFalse(prompt.contains("<candidate_resume>"))
    }

    @MainActor func testWarmFailureIsSilentAndPendingPromptRetriesBeforeSend() async throws {
        let peer = try AnswerFixture { request, _, reply, _ in
            reply(Self.final("Answer arrived", request))
        }
        let url = try await peer.start()
        defer { peer.stop() }
        var opened = 0
        let channel = AnswerChannel {
            opened += 1
            if opened <= 2 { throw URLError(.networkConnectionLost) }
            return Self.socket(url)
        }
        defer { channel.close() }
        var issue: String?
        var answer: String?
        channel.failed = { issue = $0 }
        channel.text = { if $1 { answer = $0 } }
        channel.warm()
        try await waitFor { opened == 1 }
        XCTAssertNil(issue)
        channel.ask("How do retries work?")
        try await waitFor { answer != nil || issue != nil }
        XCTAssertEqual(answer, "Answer arrived")
        XCTAssertEqual(opened, 3)
        XCTAssertNil(issue)
    }

    @MainActor func testPreservesVisiblePartialWithoutResendingDispatchedPrompt() async throws {
        let peer = try AnswerFixture { request, queue, reply, disconnect in
            reply(Self.delta("First useful text", request, event: 1))
            queue.asyncAfter(deadline: .now() + .milliseconds(120), execute: disconnect)
        }
        let url = try await peer.start()
        defer { peer.stop() }
        var opened = 0
        let channel = AnswerChannel {
            opened += 1
            return Self.socket(url)
        }
        defer { channel.close() }
        var issue: String?
        var displayed = ""
        var finalized = false
        channel.failed = { issue = $0 }
        channel.text = { displayed = $0; finalized = $1 }
        channel.ask("One prompt")
        try await waitFor { issue != nil }
        XCTAssertEqual(displayed, "First useful text")
        XCTAssertFalse(finalized)
        XCTAssertEqual(opened, 1)
    }

    @MainActor func testOnlyCorrelatedFinalCompletesTurnAndGapsCanStreamWithOrigin() async throws {
        let peer = try AnswerFixture { request, queue, reply, _ in
            reply(Self.delta("Unrelated", "different request", event: 1, origins: ["different request"]))
            reply(Self.delta("Initial", request, event: 4, origins: [request]))
            reply(Self.final("Earlier final", "different request", event: 2))
            reply(Self.delta(" detail", request, event: 4, origins: [request]))
            queue.asyncAfter(deadline: .now() + .milliseconds(120)) {
                reply(Self.final("Initial detail confirmed", request, event: 4))
            }
        }
        let url = try await peer.start()
        defer { peer.stop() }
        let channel = AnswerChannel { Self.socket(url) }
        defer { channel.close() }
        var events = [String]()
        var final = false
        channel.failed = { reason in XCTFail(reason) }
        channel.text = { events.append($0); final = $1 }
        channel.ask("Which prefix belongs to me?")
        try await waitFor { final }
        XCTAssertEqual(events, ["Initial", "Initial detail", "Initial detail confirmed"])
    }

    @MainActor func testIncompleteStreamTimesOutAndNextQuestionStartsCleanly() async throws {
        let peer = try AnswerFixture { request, _, reply, _ in
            reply(Self.delta("Partial response only", request, event: 1))
        }
        let url = try await peer.start()
        defer { peer.stop() }
        let channel = AnswerChannel(timing: .init(idle: .milliseconds(140))) { Self.socket(url) }
        defer { channel.close() }
        var detail: String?
        var answer: String?
        channel.failed = { detail = $0 }
        channel.text = { if !$1 { answer = $0 } }
        channel.ask("How are sockets closed?")
        try await waitFor { detail != nil }
        XCTAssertEqual(answer, "Partial response only")
        XCTAssertTrue(detail?.contains("stream stopped") == true)
        detail = nil
        answer = nil
        channel.ask("Another question")
        try await waitFor { answer != nil }
        XCTAssertNil(detail)
    }

    @MainActor func testCompletedTurnsDoNotAccumulateForeverOnOneConnection() async throws {
        let peer = try AnswerFixture { request, _, reply, _ in
            reply(Self.final("Complete", request))
        }
        let url = try await peer.start()
        defer { peer.stop() }
        var opened = 0
        var completions = 0
        let channel = AnswerChannel {
            opened += 1
            return Self.socket(url)
        }
        defer { channel.close() }
        channel.failed = { detail in XCTFail(detail) }
        channel.text = { _, final in if final { completions += 1 } }
        for turn in 1...7 {
            channel.ask("Standalone turn \(turn)")
            try await waitFor { completions == turn }
            XCTAssertEqual(opened, turn < 7 ? 1 : 2)
        }
    }

    @MainActor private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertTrue(condition(), "The expected answer state did not arrive.")
    }

    private static func socket(_ url: URL) -> URLSessionWebSocketTask {
        let socket = URLSession.shared.webSocketTask(with: url)
        socket.resume()
        return socket
    }

    private static func final(_ answer: String, _ request: String, event: Int = 1) -> [String: Any] {
        ["type": "agent_response", "agent_response_event": [
            "agent_response": answer, "response_id": request, "event_id": event, "in_response_to_ids": [request]
        ]]
    }

    private static func delta(_ answer: String, _ request: String, event: Int, origins: [String]? = nil) -> [String: Any] {
        var part: [String: Any] = ["type": "delta", "text": answer, "response_id": request, "event_id": event]
        part["in_response_to_ids"] = origins
        return ["type": "agent_chat_response_part", "text_response_part": part]
    }
}

private final class AnswerFixture {
    typealias Handler = (String, DispatchQueue, @escaping ([String: Any]) -> Void, @escaping @Sendable () -> Void) -> Void
    private let handler: Handler
    private let queue = DispatchQueue(label: "CueDesk.tests.answer-engine")
    private let listener: NWListener
    private var connections: [NWConnection] = []

    init(handler: @escaping Handler) throws {
        self.handler = handler
        let settings = NWParameters.tcp
        settings.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        settings.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        listener = try NWListener(using: settings)
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: URL(string: "ws://127.0.0.1:\(listener.port!.rawValue)/")!)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                connections.append(connection)
                connection.start(queue: queue)
                receive(on: connection)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async {
            self.listener.cancel()
            self.connections.forEach { $0.cancel() }
            self.connections.removeAll()
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil, let data,
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            switch message["type"] as? String {
            case "conversation_initiation_client_data":
                Self.send(["type": "conversation_initiation_metadata"], through: connection)
            case "user_message":
                if let request = message["id"] as? String {
                    handler(request, queue, { Self.send($0, through: connection) }, { connection.cancel() })
                }
            default: break
            }
            receive(on: connection)
        }
    }

    private static func send(_ object: [String: Any], through connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "event", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: try? JSONSerialization.data(withJSONObject: object),
                        contentContext: context, isComplete: true, completion: .idempotent)
    }
}
