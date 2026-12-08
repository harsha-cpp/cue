import Foundation
import Network
import XCTest
@testable import CueDesk

// A loopback peer exercises the actual WebSocket framing and streaming event path.
private final class AgentPeer {
    let listener: NWListener
    let queue = DispatchQueue(label: "CueDesk.tests.peer")
    private var connections = [NWConnection]()
    private var started = false
    private let unsolicited: Bool
    private let sendsTranscripts: Bool
    private let finalDelay: TimeInterval
    private let firstConnectionError: [String: Any]?
    private let continuedPartials: Int
    private var interruptedFixture = false
    init(unsolicited: Bool = false, sendsTranscripts: Bool = true, finalDelay: TimeInterval = 0.15,
         firstConnectionError: [String: Any]? = nil, continuedPartials: Int = 0) throws {
        self.unsolicited = unsolicited
        self.sendsTranscripts = sendsTranscripts
        self.finalDelay = finalDelay
        self.firstConnectionError = firstConnectionError
        self.continuedPartials = continuedPartials
        let settings = NWParameters.tcp
        settings.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        settings.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        listener = try NWListener(using: settings)
    }
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                guard !self.started else { return }
                switch state {
                case .ready:
                    self.started = true
                    continuation.resume(returning: URL(string: "ws://127.0.0.1:\(self.listener.port!.rawValue)/")!)
                case .failed(let error):
                    self.started = true
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { connection in
                self.connections.append(connection)
                connection.start(queue: self.queue)
                if let firstConnectionError = self.firstConnectionError, self.connections.count == 1 {
                    self.send(firstConnectionError, connection)
                } else {
                    self.send(["message_type": "session_started"], connection)
                }
                self.receive(connection)
            }
            listener.start(queue: queue)
        }
    }
    func stop() {
        queue.async {
            self.listener.cancel()
            self.listener.newConnectionHandler = nil
            self.listener.stateUpdateHandler = nil
            self.connections.forEach { $0.cancel() }; self.connections = []
        }
    }
    private func receive(_ connection: NWConnection, previousTurn: Int = 0) {
        connection.receiveMessage { data, _, _, error in
            guard error == nil, let data,
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            var turn = previousTurn
            if self.sendsTranscripts, message["message_type"] as? String == "input_audio_chunk",
               let data = message["audio_base_64"] as? String, let packet = Data(base64Encoded: data), packet.count == 3200 {
                let text = packet.first == 3 ? "I worked on the reporting indexes." : "What is an index?"
                self.send(["message_type": "partial_transcript", "text": text], connection)
                self.send(["message_type": "committed_transcript", "text": text], connection)
                if self.continuedPartials > 0 {
                    for index in 1...self.continuedPartials {
                        self.queue.asyncAfter(deadline: .now() + .milliseconds(index * 40)) {
                            self.send(["message_type": "partial_transcript", "text": "Following speech \(index)"], connection)
                        }
                    }
                }
            }
            switch message["type"] as? String {
            case "conversation_initiation_client_data":
                self.send(["type": "conversation_initiation_metadata"], connection)
            case "user_message":
                guard let requestID = message["id"] as? String else { return }
                let prompt = message["text"] as? String ?? ""
                if prompt.contains("Simulate a failed revision") {
                    self.send(["type": "error", "error": "Revision fixture failed"], connection)
                    self.receive(connection, previousTurn: turn)
                    return
                }
                let text = prompt.contains("Current interview input: What is an index?") ? "Index lookup" : prompt
                turn += 1
                let eventID = turn
                if !self.interruptedFixture, prompt.hasSuffix("Current interview input: What is a broken stream?") {
                    self.interruptedFixture = true
                    self.sendPart("Incomplete fixture phrase", responseID: requestID, eventID: eventID, connection)
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(80)) {
                        self.send(["type": "error", "error": "Fixture answer interrupted"], connection)
                    }
                    self.receive(connection, previousTurn: turn)
                    return
                }
                if self.unsolicited {
                    self.sendPart("Welcome", responseID: "greeting", eventID: 0, connection)
                    self.sendFinal("Welcome complete", responseID: "greeting", eventID: 0, requestIDs: [], connection)
                }
                self.sendPart(text, responseID: requestID, eventID: eventID, connection)
                if self.unsolicited {
                    self.sendFinal("Unrelated reply", responseID: "old", eventID: eventID - 1, requestIDs: ["previous"], connection)
                }
                self.queue.asyncAfter(deadline: .now() + self.finalDelay) {
                    self.sendFinal(text + " complete", responseID: requestID, eventID: eventID, requestIDs: [requestID], connection)
                }
            default: break
            }
            self.receive(connection, previousTurn: turn)
        }
    }
    private func sendPart(_ text: String, responseID: String, eventID: Int, _ connection: NWConnection) {
        send(["type": "agent_chat_response_part", "text_response_part": [
            "type": "delta", "text": text, "event_id": eventID, "response_id": responseID
        ]], connection)
    }
    private func sendFinal(_ text: String, responseID: String, eventID: Int, requestIDs: [String], _ connection: NWConnection) {
        send(["type": "agent_response", "agent_response_event": [
            "agent_response": text, "response_id": responseID, "event_id": eventID, "in_response_to_ids": requestIDs
        ]], connection)
    }
    private func send(_ event: [String: Any], _ connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "event", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: try? JSONSerialization.data(withJSONObject: event), contentContext: context, isComplete: true, completion: .idempotent)
    }
}

final class AgentTests: XCTestCase {
    private struct CallFixture: AudioCapturing {
        func start(source: AudioSource) throws -> AsyncThrowingStream<Data, Error> {
            audioFixture(byte: 1)
        }
        func stop() {}
    }

    private struct MicFixture: CandidateAudioCapturing {
        var onStart: () -> Void = {}

        func start() async throws -> AsyncThrowingStream<Data, Error> {
            onStart()
            return audioFixture(byte: 3)
        }
        func stop() {}
    }

    @MainActor func testPreflightValidatesSpeechWithoutCreatingCards() async throws {
        let server = try AgentPeer()
        let url = try await server.start()
        defer { server.stop() }
        let session = Session(capture: CallFixture(), openTranscription: { testSocket(url) })
        session.sourceID = "*"
        session.beginPreflight()
        defer { session.stop() }
        try await waitFor { !session.preflightActive }
        XCTAssertEqual(session.preflightText, "What is an index?")
        XCTAssertGreaterThan(session.preflightAudioLevel, 0)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertTrue(session.transcript.isEmpty)
        XCTAssertTrue(session.cards.isEmpty)
        session.sourceID = "different audio source"
        XCTAssertTrue(session.preflightText.isEmpty)
        XCTAssertEqual(session.preflightAudioLevel, 0)
    }

    @MainActor func testManualAnswerAndInPlaceCorrectionKeepCardIdentity() async throws {
        let server = try AgentPeer()
        let url = try await server.start()
        defer { server.stop() }
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) })
        session.sourceID = "*"
        session.generationMode = .manual
        session.start()
        defer { session.stop() }
        try await waitFor { session.hasUnansweredDetectedQuestion }
        XCTAssertTrue(session.cards.isEmpty)
        session.answerLatestQuestion()
        session.answerLatestQuestion()
        try await waitFor { session.cards.first?.answer == "Index lookup complete" }
        let id = try XCTUnwrap(session.cards.first?.id)
        session.editQuestion(id: id, text: "What is a covering index?")
        try await waitFor { !session.writing }
        XCTAssertEqual(session.cards.map(\.id), [id])
        XCTAssertEqual(session.cards.first?.question, "What is a covering index?")
        XCTAssertTrue(session.cards.first?.answer.contains("What is a covering index?") == true)
        XCTAssertEqual(session.latestDetectedQuestion, "What is a covering index?")
        var reviewedQuestions: [String] = []
        session.onStop = { review in reviewedQuestions = review.items.map(\.question) }
        session.commit("Could you explain write amplification?")
        session.stop()
        XCTAssertEqual(reviewedQuestions, ["What is a covering index?", "Could you explain write amplification?"])
    }

    @MainActor func testInterruptedPartialIsExcludedFromHistoryAndCanBeRetried() async throws {
        let peer = try AgentPeer(sendsTranscripts: false)
        let url = try await peer.start()
        defer { peer.stop() }
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) })
        session.sourceID = "*"
        session.generationMode = .manual
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.phase == .listening }
        session.commit("What is a broken stream?")
        session.answerLatestQuestion()
        try await waitFor { session.issue == "Fixture answer interrupted" }
        let interrupted = try XCTUnwrap(session.cards.first)
        XCTAssertEqual(interrupted.answer, "Incomplete fixture phrase")
        XCTAssertTrue(interrupted.finalizedAnswer.isEmpty)
        XCTAssertTrue(session.hasUnansweredDetectedQuestion)

        session.ask("What about that example?")
        try await waitFor { session.cards.last?.status == .complete }
        XCTAssertFalse(session.cards.last?.answer.contains("Incomplete fixture phrase") ?? true)

        session.answerLatestQuestion()
        try await waitFor { session.cards.first?.status == .complete }
        XCTAssertEqual(session.cards.first?.id, interrupted.id)
        XCTAssertEqual(session.cards.count, 2)
        XCTAssertFalse(session.hasUnansweredDetectedQuestion)
    }

    @MainActor func testPauseAllowsRetryOnTheSameAnswerCard() async throws {
        let peer = try AgentPeer(sendsTranscripts: false, finalDelay: 0.45)
        let url = try await peer.start()
        defer { peer.stop() }
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) })
        session.sourceID = "*"
        session.generationMode = .manual
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.phase == .listening }
        session.commit("What is an index?")
        session.answerLatestQuestion()
        try await waitFor { session.cards.first?.answer == "Index lookup" }
        let id = try XCTUnwrap(session.cards.first?.id)

        session.pause()
        XCTAssertEqual(session.cards.first?.answer, "Index lookup")
        XCTAssertTrue(session.hasUnansweredDetectedQuestion)
        session.start(showInterface: false)
        try await waitFor { session.phase == .listening }
        session.answerLatestQuestion()
        try await waitFor { session.cards.first?.answer == "Index lookup complete" }
        XCTAssertEqual(session.cards.map(\.id), [id])
    }

    @MainActor func testShortcutPromotesTheQueuedQuestionWithoutDuplicatingIt() async throws {
        let peer = try AgentPeer(sendsTranscripts: false, finalDelay: 0.9)
        let url = try await peer.start()
        defer { peer.stop() }
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) }, questionQuietInterval: .milliseconds(180))
        session.sourceID = "*"
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.phase == .listening }
        session.commit("What is an index?")
        try await waitFor { session.cards.first?.answer == "Index lookup" }
        session.commit("How does a covering index work?")
        try await waitFor { session.cards.count == 2 }
        session.commit("What are composite indexes?")
        try await waitFor { session.cards.count == 3 }
        let second = session.cards[1].id
        let latest = session.cards[2].id

        session.answerLatestQuestion()
        try await waitFor { session.cards.first?.status == .complete }
        XCTAssertEqual(session.writingCardID, latest)
        XCTAssertTrue(session.isAnswerQueued(second))
        XCTAssertEqual(session.cards.count, 3)
    }

    @MainActor func testRepeatedTranscriptTextKeepsDistinctQuestionIdentity() async throws {
        let peer = try AgentPeer(sendsTranscripts: false)
        let url = try await peer.start()
        defer { peer.stop() }
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) }, questionQuietInterval: .milliseconds(180))
        session.sourceID = "*"
        session.generationMode = .manual
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.phase == .listening }
        session.commit("What is an index?")
        try await waitFor { session.recordedQuestions.count == 1 }
        session.commit("What is a rollback?")
        try await waitFor { session.recordedQuestions.count == 2 }
        session.commit("What is an index?")
        try await waitFor { session.recordedQuestions.count == 3 }
        let first = session.transcriptTurns[0]
        let repeated = session.transcriptTurns[2]

        session.answerTranscript(first.id)
        try await waitFor { session.cards.first?.status == .complete }
        XCTAssertEqual(session.cards.first?.questionID, first.id)
        XCTAssertTrue(session.hasUnansweredDetectedQuestion)
        session.answerTranscript(repeated.id)
        try await waitFor { session.cards.last?.status == .complete }
        XCTAssertEqual(session.cards.compactMap(\.questionID), [first.id, repeated.id])
    }

    @MainActor func testRelayRateLimitUsesBackoffAndReconnects() async throws {
        let transcription = try AgentPeer(sendsTranscripts: false, firstConnectionError: [
            "message_type": "error", "error": "Rate limited by fixture",
            "code": "rate_limited", "retry_after_ms": 70,
        ])
        let answers = try AgentPeer(sendsTranscripts: false)
        let transcriptionURL = try await transcription.start()
        let answerURL = try await answers.start()
        defer { transcription.stop(); answers.stop() }
        var connections = [ContinuousClock.Instant]()
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(answerURL) },
                              openTranscription: {
            connections.append(.now)
            return testSocket(transcriptionURL)
        }, reconnectDelays: [.milliseconds(10)])
        session.sourceID = "*"
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.phase == .listening }
        XCTAssertEqual(connections.count, 2)
        guard connections.count == 2 else { return }
        XCTAssertGreaterThanOrEqual(connections[0].duration(to: connections[1]), .milliseconds(70))
    }

    @MainActor func testAllSystemAudioRequiresAnExplicitChoice() throws {
        let name = "CueDesk.source-tests.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        preferences.set("*", forKey: "source")
        // Only system audio is available, so Automatic has no call app to choose.
        let session = Session(capture: CallFixture(), preferences: preferences, discoverSources: { [.system] })
        XCTAssertTrue(session.isAutomaticSource)
        XCTAssertNil(session.detectedSource)
        session.start(showInterface: false)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(session.issue.isEmpty)
        session.beginPreflight()
        XCTAssertFalse(session.preflightActive)

        preferences.set("*", forKey: "callAudioSource")
        XCTAssertEqual(Session(capture: CallFixture(), preferences: preferences).captureScope, "All system audio")
    }

    @MainActor func testAutomaticSourceStartsWithTheDetectedCallApp() async throws {
        let server = try AgentPeer()
        let url = try await server.start()
        defer { server.stop() }
        let name = "CueDesk.automatic-tests.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let chrome = AudioSource(id: "com.google.Chrome", name: "Google Chrome", processes: [41])
        let zoom = AudioSource(id: "us.zoom.xos", name: "zoom.us", processes: [42])
        let session = Session(capture: CallFixture(), openTranscription: { testSocket(url) }, preferences: preferences,
                              discoverSources: { [.system, chrome, zoom] }, isPlaying: { $0.id == chrome.id })
        XCTAssertEqual(session.detectedSource?.id, chrome.id, "The app playing audio outranks an idle call app")
        XCTAssertEqual(session.captureScope, "Google Chrome")
        session.start(showInterface: false)
        defer { session.stop() }
        XCTAssertEqual(session.activeSource?.id, chrome.id)
        try await waitFor { session.phase == .listening }
        XCTAssertEqual(session.captureScope, "Google Chrome")
        XCTAssertEqual(preferences.string(forKey: "callAudioSource"), AudioSource.automaticID)
    }

    func testCallAppDetectionRanksPlayingCallAppsAndIgnoresMediaPlayers() {
        let zoom = AudioSource(id: "us.zoom.xos", name: "zoom.us", processes: [1])
        let chrome = AudioSource(id: "com.google.Chrome", name: "Google Chrome", processes: [2])
        let meet = AudioSource(id: "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan", name: "Google Meet", processes: [3])
        let music = AudioSource(id: "com.spotify.client", name: "Spotify", processes: [4])
        let notes = AudioSource(id: "com.apple.Notes", name: "Notes", processes: [5])
        let choose = { (sources: [AudioSource], playing: Set<String>) in
            CallAppDetection.choose(from: [.system] + sources) { playing.contains($0.id) }?.id
        }
        XCTAssertNil(choose([], []))
        XCTAssertNil(choose([music, notes], [music.id]), "Media players never stand in for the call")
        XCTAssertNil(choose([notes], []), "An idle app that is neither a call app nor a browser is ignored")
        XCTAssertEqual(choose([chrome, zoom], []), zoom.id, "Call apps outrank idle browsers")
        XCTAssertEqual(choose([chrome, zoom], [chrome.id]), chrome.id, "Playing audio outranks an idle call app")
        XCTAssertEqual(choose([chrome, zoom], [chrome.id, zoom.id]), zoom.id)
        XCTAssertEqual(choose([meet, chrome], []), meet.id, "Installed web meeting apps count as call apps")
        XCTAssertEqual(choose([notes, chrome], [notes.id]), notes.id, "An unknown app playing audio can still be the call")
    }

    @MainActor func testWrittenModeNeedsNoAudioSourceAndResumesWithoutOpeningTranscription() async throws {
        let peer = try AgentPeer(sendsTranscripts: false)
        let url = try await peer.start()
        defer { peer.stop() }
        let name = "CueDesk.written-tests.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        var transcriptionOpens = 0
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: {
            transcriptionOpens += 1
            return testSocket(url)
        }, preferences: preferences)
        session.transcriptionLanguage = .spanish
        session.startWritten()
        defer { session.stop() }
        XCTAssertTrue(session.isWritten)
        XCTAssertEqual(session.phase, .listening)
        XCTAssertTrue(session.sourceID.isEmpty)

        session.ask("¿Cómo funciona una transacción?")
        try await waitFor { session.cards.first?.status == .complete }
        let answer = try XCTUnwrap(session.cards.first?.answer)
        XCTAssertTrue(answer.contains("Write the answer in Spanish."))
        session.pause()
        session.start(showInterface: false)
        session.ask("¿Y cuando hay un error?")
        try await waitFor { session.cards.count == 2 && session.cards.last?.status == .complete }
        XCTAssertEqual(transcriptionOpens, 0)
        XCTAssertTrue(session.transcript.isEmpty)
        XCTAssertEqual(preferences.string(forKey: "interviewLanguage"), "es")
        var review: InterviewReview?
        session.onStop = { review = $0 }
        session.stop()
        XCTAssertEqual(review?.sessionTitle, "Written prompts")
        XCTAssertEqual(review?.transcriptionLanguage, .spanish)
    }

    func testProviderChecksBothWebSocketHandshakesAndSurfacesSafeFailure() async throws {
        let peer = try AgentPeer(sendsTranscripts: false)
        let url = try await peer.start()
        defer { peer.stop() }
        try await ProviderCheck.transcription.verify(timeout: .seconds(3)) { _ in testSocket(url) }
        try await ProviderCheck.answers.verify(timeout: .seconds(3)) { _ in testSocket(url) }
        try await ProviderCheck.sampleAnswer.verify(timeout: .seconds(3)) { _ in testSocket(url) }

        let denied = try AgentPeer(sendsTranscripts: false, firstConnectionError: [
            "type": "error", "message_type": "error", "error": "Fixture denied access", "code": "authentication",
        ])
        let deniedURL = try await denied.start()
        defer { denied.stop() }
        do {
            try await ProviderCheck.transcription.verify(timeout: .seconds(3)) { _ in testSocket(deniedURL) }
            XCTFail("Expected provider authentication to fail")
        } catch let failure as ProviderFailure {
            XCTAssertEqual(failure.localizedDescription, "Fixture denied access")
            XCTAssertFalse(failure.retryable)
        }
    }

    @MainActor func testContinuedTranscriptionPartialsKeepAutomaticSubmissionWaiting() async throws {
        let peer = try AgentPeer(continuedPartials: 50)
        let url = try await peer.start()
        defer { peer.stop() }
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) })
        session.sourceID = "*"
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.transcript.first == "What is an index?" }

        try await Task.sleep(for: .milliseconds(1250))
        XCTAssertTrue(session.cards.isEmpty)
        XCTAssertTrue(session.partial.hasPrefix("Following speech"))
        try await Task.sleep(for: .milliseconds(900))
        session.commit("How would you measure it?")
        try await waitFor { session.cards.first?.status == .complete }
        XCTAssertEqual(session.cards.map(\.question), ["What is an index? How would you measure it?"])
    }

    @MainActor func testQuestionAndConstraintSendOneCardAfterQuiet() async throws {
        let peer = try AgentPeer(sendsTranscripts: false)
        let url = try await peer.start()
        defer { peer.stop() }
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) }, questionQuietInterval: .milliseconds(250))
        session.sourceID = "*"
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.phase == .listening }
        session.commit("How do you reverse a list?")
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertTrue(session.cards.isEmpty)
        session.commit("Use only constant extra space.")
        try await waitFor {
            session.cards.first?.status == .complete && session.cards.first?.question.contains("constant extra space") == true
        }
        let id = try XCTUnwrap(session.cards.first?.id)
        XCTAssertEqual(session.cards.count, 1)
        XCTAssertEqual(session.cards.first?.question, "How do you reverse a list? Use only constant extra space.")
        session.commit("What is a database index?")
        try await waitFor { session.cards.count == 2 && session.cards.last?.status == .complete }
        XCTAssertEqual(session.cards.first?.id, id)
        XCTAssertEqual(session.cards.last?.question, "What is a database index?")
    }

    @MainActor func testChangingSelectedSourcesStartsANewAnswerConversation() async throws {
        let server = try AgentPeer(sendsTranscripts: false)
        let url = try await server.start()
        defer { server.stop() }
        var answerConnections = 0
        let session = Session(capture: CallFixture(), answers: AnswerChannel {
            answerConnections += 1
            return testSocket(url)
        }, openTranscription: { testSocket(url) })
        session.sourceID = "*"
        session.context.stories = [InterviewStory(title: "Rollback", action: "Rollback rehearsal")]
        session.round = .hr
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.phase == .listening }
        session.ask("Tell me about rollback.")
        try await waitFor { session.cards.first?.status == .complete }
        XCTAssertEqual(answerConnections, 1)
        XCTAssertTrue(session.cards.first?.answer.contains("Rollback rehearsal") == true)

        session.context.stories = []
        session.ask("What about that example?")
        try await waitFor { session.cards.last?.status == .complete }
        XCTAssertEqual(answerConnections, 2)
        XCTAssertFalse(session.cards.last?.answer.contains("Rollback rehearsal") ?? true)
    }

    @MainActor func testReconnectPreservesAnswerAndSuppressesProviderReplay() async throws {
        let server = try AgentPeer()
        let url = try await server.start()
        defer { server.stop() }
        var callSocket: URLSessionWebSocketTask?
        var connections = 0
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) }, openTranscription: {
            connections += 1
            let socket = testSocket(url)
            callSocket = socket
            return socket
        }, reconnectDelays: [.milliseconds(2200)], questionQuietInterval: .milliseconds(180))
        session.sourceID = "*"
        session.start()
        defer { session.stop() }
        try await waitFor { session.cards.first?.answer == "Index lookup complete" }
        let card = try XCTUnwrap(session.cards.first)
        callSocket?.cancel(with: .goingAway, reason: nil)
        try await waitFor { connections == 2 && session.phase == .listening && session.transcript.count == 2 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(session.cards.map(\.id), [card.id])
        XCTAssertEqual(session.cards.first?.answer, card.answer)
        XCTAssertFalse(session.reconnecting)
        XCTAssertEqual(Array(session.recordedQuestions.values), ["What is an index?"])
    }

    @MainActor func testCandidateAudioIsOptInAndSeparatedFromQuestions() async throws {
        let server = try AgentPeer()
        let url = try await server.start()
        defer { server.stop() }
        var connections = 0
        var microphoneStarts = 0
        var microphoneSocket: URLSessionWebSocketTask?
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) }, openTranscription: {
            connections += 1
            let socket = testSocket(url)
            if connections > 1 { microphoneSocket = socket }
            return socket
        }, microphone: MicFixture { microphoneStarts += 1 }, reconnectDelays: [.milliseconds(80)])
        session.sourceID = "*"
        session.start()
        defer { session.stop() }
        try await waitFor { session.cards.first?.answer == "Index lookup complete" }
        XCTAssertEqual(connections, 1)
        XCTAssertTrue(session.microphoneTranscript.isEmpty)
        session.microphoneEnabled = true
        try await waitFor { !session.microphoneTranscript.isEmpty }
        XCTAssertEqual(connections, 2)
        XCTAssertEqual(session.microphoneTranscript, ["I worked on the reporting indexes."])
        XCTAssertEqual(session.transcript, ["What is an index?"])
        XCTAssertEqual(session.cards.count, 1)
        microphoneSocket?.cancel(with: .goingAway, reason: nil)
        try await waitFor { microphoneStarts == 2 }
        XCTAssertEqual(connections, 3)
        XCTAssertEqual(session.phase, .listening)
        XCTAssertFalse(session.reconnecting)
        XCTAssertEqual(session.microphoneTranscript, ["I worked on the reporting indexes."])
        session.microphoneEnabled = false
        XCTAssertTrue(session.microphoneTranscript.isEmpty)
    }

    @MainActor func testVoiceRepeatSubmitsOnceWithoutAddingCandidateContext() async throws {
        let server = try AgentPeer()
        let url = try await server.start()
        defer { server.stop() }
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) }, microphone: MicFixture())
        session.sourceID = AudioSource.system.id
        session.generationMode = .manual
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { !session.transcript.isEmpty }
        session.toggleQuestionRepeat()
        try await waitFor { session.questionRepeatReady }
        XCTAssertTrue(session.cards.isEmpty)
        session.toggleQuestionRepeat()
        session.toggleQuestionRepeat()
        try await waitFor { !session.repeatingQuestionFromMicrophone }
        XCTAssertEqual(session.cards.map(\.question), ["I worked on the reporting indexes."])
        XCTAssertFalse(session.microphoneEnabled)
        XCTAssertTrue(session.microphoneTranscript.isEmpty)
        XCTAssertEqual(session.transcript, ["What is an index?"])
    }

    @MainActor func testNewQuestionsQueueUntilCurrentAnswerFinishes() async throws {
        let server = try AgentPeer(sendsTranscripts: false, finalDelay: 0.65)
        let url = try await server.start()
        defer { server.stop() }
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) }, questionQuietInterval: .milliseconds(180))
        session.sourceID = "*"
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.phase == .listening }
        session.commit("What is an index?")
        try await waitFor { session.cards.first?.answer == "Index lookup" }
        let first = try XCTUnwrap(session.cards.first)

        session.commit("How does a covering index work?")
        try await waitFor { session.cards.count == 2 }
        let second = try XCTUnwrap(session.cards.last)
        XCTAssertEqual(session.writingCardID, first.id)
        XCTAssertTrue(session.isAnswerQueued(second.id))

        session.ask("Give me a small database example.")
        let requested = try XCTUnwrap(session.cards.last)
        XCTAssertTrue(session.isAnswerQueued(requested.id))
        try await waitFor { session.writingCardID == requested.id }
        XCTAssertEqual(session.cards.first?.answer, "Index lookup complete")
        XCTAssertTrue(session.isAnswerQueued(second.id))
        try await waitFor { !session.writing }
        XCTAssertEqual(session.cards.map(\.id), [first.id, second.id, requested.id])
        XCTAssertTrue(session.cards.allSatisfy { $0.answer.hasSuffix(" complete") })

        session.refineAnswer(id: first.id, instruction: "Simulate a failed revision")
        try await waitFor { !session.writing }
        XCTAssertEqual(session.cards.first?.answer, "Index lookup complete")
        XCTAssertFalse(session.issue.isEmpty)
    }

    @MainActor func testAnswerLatestIgnoresUnfinishedAndConversationalTurns() async throws {
        let session = Session()
        session.phase = .listening
        session.generationMode = .manual
        defer { session.stop() }
        session.commit("That sounds good.")
        session.commit("Uh, like, \"A, B, C, A, B, C.\"")
        session.commit("Do you mean I have to answer? Are you asking about APIs?")
        session.commit("How would you")
        session.answerLatestQuestion()
        XCTAssertTrue(session.cards.isEmpty)
        XCTAssertEqual(session.latestDetectedQuestion, "")
    }

    @MainActor func testAnswerShortcutWaitsForTheLastCommitAndSendsOnlyOnce() async throws {
        let peer = try AgentPeer(sendsTranscripts: false)
        let url = try await peer.start()
        defer { peer.stop() }
        let session = Session(capture: CallFixture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) })
        session.sourceID = "*"
        session.generationMode = .manual
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.phase == .listening }

        session.commit("How would you")
        session.partial = "avoid duplicate writes?"
        session.answerLatestQuestion()
        XCTAssertTrue(session.cards.isEmpty)
        session.commit("avoid duplicate writes?")
        try await waitFor { session.cards.first?.status == .complete }
        XCTAssertEqual(session.cards.map(\.question), ["How would you avoid duplicate writes?"])

        session.answerLatestQuestion()
        XCTAssertFalse(session.writing)
        XCTAssertEqual(session.cards.count, 1)
    }

    @MainActor func testEndedCaptureDoesNotLeaveSessionListening() async throws {
        struct EndedCapture: AudioCapturing {
            func start(source: AudioSource) throws -> AsyncThrowingStream<Data, Error> {
                AsyncThrowingStream { $0.finish() }
            }
            func stop() {}
        }
        let server = try AgentPeer(sendsTranscripts: false)
        let url = try await server.start()
        defer { server.stop() }
        let session = Session(capture: EndedCapture(), answers: AnswerChannel { testSocket(url) },
                              openTranscription: { testSocket(url) }, reconnectDelays: [])
        session.sourceID = "*"
        session.start(showInterface: false)
        defer { session.stop() }
        try await waitFor { session.phase == .paused }
        XCTAssertTrue(session.issue.contains("audio stream stopped"))
    }

    @MainActor private func waitFor(_ predicate: @MainActor () -> Bool) async throws {
        for _ in 0..<100 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out waiting for session state.")
    }

    @MainActor func testGreetingsAndUnrelatedRepliesDoNotReplaceAnswers() async throws {
        let server = try AgentPeer(unsolicited: true)
        let url = try await server.start()
        defer { server.stop() }
        let channel = AnswerChannel {
            let socket = URLSession.shared.webSocketTask(with: url)
            socket.resume()
            return socket
        }
        defer { channel.close() }
        var events = [String]()
        channel.failed = { error in XCTFail(error) }
        let first = expectation(description: "First confirmed response")
        let second = expectation(description: "Second confirmed response")
        channel.text = { text, final in
            events.append(text)
            if final && text == "first complete" { first.fulfill() }
            if final && text == "second complete" { second.fulfill() }
        }
        channel.ask("first")
        await fulfillment(of: [first], timeout: 4)
        channel.ask("second")
        await fulfillment(of: [second], timeout: 4)
        XCTAssertEqual(events, ["first", "first complete", "second", "second complete"])
    }

    @MainActor func testAudibleNonSpeechDoesNotReconnectTranscription() async throws {
        final class Fixture: AudioCapturing {
            func start(source: AudioSource) throws -> AsyncThrowingStream<Data, Error> {
                AsyncThrowingStream { sink in
                    for _ in 0..<80 { sink.yield(Data(repeating: 7, count: 3200)) }
                }
            }
            func stop() {}
        }
        let server = try AgentPeer(sendsTranscripts: false)
        let url = try await server.start()
        defer { server.stop() }
        func connect() -> URLSessionWebSocketTask {
            let socket = URLSession.shared.webSocketTask(with: url)
            socket.resume()
            return socket
        }
        let session = Session(capture: Fixture(),
                              answers: AnswerChannel { connect() }, openTranscription: { connect() }, reconnectDelays: [])
        session.sourceID = "*"
        session.start()
        defer { session.stop() }
        try await waitFor { session.noSpeech }
        XCTAssertEqual(session.phase, .listening)
        XCTAssertTrue(session.issue.isEmpty)
    }

    @MainActor func testAudioToDisplayedAnswer() async throws {
        final class Fixture: AudioCapturing {
            func start(source: AudioSource) throws -> AsyncThrowingStream<Data, Error> {
                AsyncThrowingStream { sink in
                    sink.yield(Data(repeating: 1, count: 3200))
                }
            }
            func stop() {}
        }
        let server = try AgentPeer()
        let url = try await server.start()
        defer { server.stop() }
        func connect() -> URLSessionWebSocketTask {
            let socket = URLSession.shared.webSocketTask(with: url)
            socket.resume()
            return socket
        }
        let session = Session(capture: Fixture(),
                              answers: AnswerChannel { connect() }, openTranscription: { connect() })
        session.sourceID = "*"
        session.start()
        defer { session.stop() }
        for _ in 0..<80 {
            if session.cards.last?.answer == "Index lookup complete" { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(session.phase, .listening)
        XCTAssertEqual(session.transcript, ["What is an index?"])
        XCTAssertEqual(session.cards.last?.answer, "Index lookup complete")
        XCTAssertFalse(session.writing)
        XCTAssertTrue(session.issue.isEmpty, session.issue)
    }
    @MainActor func testStreamingAndInterruptingAnswer() async throws {
        let server = try AgentPeer()
        let url = try await server.start()
        defer { server.stop() }
        let channel = AnswerChannel {
            let socket = URLSession.shared.webSocketTask(with: url)
            socket.resume()
            return socket
        }
        defer { channel.close() }
        let first = expectation(description: "First delta")
        let finished = expectation(description: "New answer")
        var events = [String]()
        channel.failed = { error in XCTFail(error) }
        channel.text = { text, final in
            events.append(text)
            if text == "first" { first.fulfill() }
            if final && text == "second complete" { finished.fulfill() }
        }
        channel.ask("first")
        await fulfillment(of: [first], timeout: 4)
        channel.ask("second")
        await fulfillment(of: [finished], timeout: 4)
        XCTAssertEqual(events, ["first", "second", "second complete"])
    }
}

private func audioFixture(byte: UInt8) -> AsyncThrowingStream<Data, Error> {
    AsyncThrowingStream { sink in
        sink.yield(Data(repeating: byte, count: 3200))
    }
}

private func testSocket(_ url: URL) -> URLSessionWebSocketTask {
    let socket = URLSession.shared.webSocketTask(with: url)
    socket.resume()
    return socket
}
