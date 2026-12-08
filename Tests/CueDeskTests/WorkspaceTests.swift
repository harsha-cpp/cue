import Foundation
import Network
import XCTest
@testable import CueDesk

final class WorkspaceTests: XCTestCase {
    @MainActor
    func testProfileReloadsTechnicalContextDocumentsAndStories() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = directory.appending(path: "library.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let preferenceName = "CueDesk.profile-language.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: preferenceName))
        defer { preferences.removePersistentDomain(forName: preferenceName) }
        let session = Session(preferences: preferences)
        session.round = .hr
        session.transcriptionLanguage = .french
        session.job = Attachment(name: "Analyst", text: "Look for SQL and communication skills.")
        session.resume = Attachment(name: "Resume", text: "Led the PostgreSQL migration.")
        session.context.role = "Analyst"
        session.context.language = "Python"
        session.context.sqlDialect = "PostgreSQL"
        session.context.scratchpad = "orders(customer_id, total)"
        session.context.vocabulary = "PostgreSQL, dbt"
        let first = InterviewWorkspace(libraryURL: url)
        let story = InterviewStory(title: "Migration", action: "Wrote the validation suite", result: "Validated the cutover")
        XCTAssertTrue(first.saveStory(story, to: session))
        first.selectStory(story, enabled: true, session: session)
        first.saveProfile(name: "Analyst interview", replacing: nil, session: session)

        let second = InterviewWorkspace(libraryURL: url)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
        let profile = try XCTUnwrap(second.profiles.first)
        let reloaded = Session(preferences: preferences)
        reloaded.transcriptionLanguage = .english
        second.applyProfile(profile, to: reloaded)
        XCTAssertEqual(profile.name, "Analyst interview")
        XCTAssertEqual(reloaded.context, session.context)
        XCTAssertEqual(reloaded.job, session.job)
        XCTAssertEqual(reloaded.resume, session.resume)
        XCTAssertEqual(reloaded.round, .hr)
        XCTAssertEqual(reloaded.transcriptionLanguage, .french)

        second.removeStory(story.id, from: reloaded)
        let third = InterviewWorkspace(libraryURL: url)
        XCTAssertTrue(third.stories.isEmpty)
        XCTAssertTrue(try XCTUnwrap(third.profiles.first).context.stories.isEmpty)
    }

    @MainActor
    func testUnreadableLibraryIsPreserved() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "library.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Data("not valid JSON".utf8)
        try original.write(to: url)

        let workspace = InterviewWorkspace(libraryURL: url)
        workspace.saveProfile(name: "New profile", replacing: nil, session: Session())

        XCTAssertFalse(workspace.issue.isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    @MainActor
    func testLibraryMutationsPreserveOtherInstancesChanges() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = directory.appending(path: "library.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = InterviewWorkspace(libraryURL: url)
        let second = InterviewWorkspace(libraryURL: url)
        let session = Session()
        let story = InterviewStory(title: "Rollout", action: "Tested the rollout", result: "No interruption")

        first.saveProfile(name: "First profile", replacing: nil, session: session)
        let firstID = try XCTUnwrap(first.activeProfileID)
        XCTAssertTrue(second.saveStory(story, to: session))
        second.selectStory(story, enabled: true, session: session)
        second.saveProfile(name: "Second profile", replacing: nil, session: session)
        first.removeProfile(firstID)

        var edited = story
        edited.result = "No dropped requests"
        XCTAssertTrue(second.saveStory(edited, to: session))
        let current = InterviewWorkspace(libraryURL: url)
        XCTAssertEqual(current.profiles.map(\.name), ["Second profile"])
        XCTAssertEqual(current.stories, [edited])

        second.removeStory(edited.id, from: session)
        XCTAssertFalse(current.saveStory(edited, to: session))
        XCTAssertFalse(current.issue.isEmpty)
        let latest = InterviewWorkspace(libraryURL: url)
        XCTAssertTrue(latest.stories.isEmpty)
        XCTAssertTrue(try XCTUnwrap(latest.profiles.first).context.stories.isEmpty)
    }

    @MainActor
    func testExistingWorkspaceDoesNotReplaceLibraryThatBecomesUnreadable() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = directory.appending(path: "library.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = InterviewWorkspace(libraryURL: url)
        let session = Session()
        workspace.saveProfile(name: "First profile", replacing: nil, session: session)
        let damaged = Data("Not JSON".utf8)
        try damaged.write(to: url, options: .atomic)

        workspace.saveProfile(name: "Second profile", replacing: nil, session: session)

        XCTAssertFalse(workspace.issue.isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), damaged)
    }

    func testReviewIncludesManualQuestionsAndOnlyExportsChosenRecords() throws {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let reviewed = AnswerCard(question: "What is a hash join?", answer: "Uses a hash table.", round: .technical,
                                  questionID: 1, askedAt: start)
        let written = AnswerCard(question: "Written schema prompt", round: .technical,
                                 askedAt: start.addingTimeInterval(20))
        var snapshot = try XCTUnwrap(InterviewReview.live(
            cards: [reviewed, written],
            questions: [
                DetectedQuestion(id: 1, text: reviewed.question, askedAt: start, transcriptIDs: [1]),
                DetectedQuestion(id: 2, text: "Give me a real example of a migration.",
                                 askedAt: start.addingTimeInterval(10), transcriptIDs: [2])
            ],
            candidate: [TranscriptTurn(id: 1, text: "Unselected private transcript", at: start.addingTimeInterval(11))]))
        XCTAssertEqual(snapshot.items.count, 3)
        XCTAssertEqual(snapshot.items.last?.id, written.id)
        snapshot.items[0].notes = "Add a concrete memory trade-off."
        snapshot.items[1].notes = "Do not export this note."
        let export = snapshot.exportText(selection: [reviewed.id])
        XCTAssertTrue(export.contains("What is a hash join?"))
        XCTAssertTrue(export.contains("Add a concrete memory trade-off."))
        XCTAssertFalse(export.contains("real example"))
        XCTAssertFalse(export.contains("Do not export"))
        XCTAssertFalse(export.contains("private transcript"))
    }

    func testReviewMatchesRepeatedQuestionsAndCoachingSpeechByTurn() throws {
        let firstTime = Date(timeIntervalSinceReferenceDate: 100)
        let secondTime = firstTime.addingTimeInterval(10)
        let question = "How did you validate it?"
        var laterAnswer = AnswerCard(question: "How did you validate the second migration?",
                                     answer: "Run the comparison suite.", round: .technical,
                                     questionID: 20, askedAt: secondTime)
        laterAnswer.answer = "An unfinished revision"
        let review = try XCTUnwrap(InterviewReview.live(
            cards: [laterAnswer],
            questions: [
                DetectedQuestion(id: 10, text: question, askedAt: firstTime, transcriptIDs: [10]),
                DetectedQuestion(id: 20, text: question, askedAt: secondTime, transcriptIDs: [20])
            ],
            candidate: [
                TranscriptTurn(id: 1, text: "Before the questions", at: firstTime.addingTimeInterval(-1)),
                TranscriptTurn(id: 2, text: "We checked the row counts.", at: firstTime.addingTimeInterval(1)),
                TranscriptTurn(id: 3, text: "We checked the comparison suite.", at: secondTime)
            ]))

        XCTAssertEqual(review.items.map(\.questionID), [10, 20])
        XCTAssertTrue(review.items[0].suggestion.isEmpty)
        XCTAssertEqual(review.items[1].id, laterAnswer.id)
        XCTAssertEqual(review.items[1].question, laterAnswer.question)
        XCTAssertEqual(review.items[1].suggestion, "Run the comparison suite.")
        let coaching = try XCTUnwrap(review.coachingPrompt(selection: [laterAnswer.id], includeCandidateSpeech: true))
        XCTAssertTrue(coaching.contains("We checked the comparison suite."))
        XCTAssertFalse(coaching.contains("We checked the row counts."))
        XCTAssertFalse(coaching.contains("Before the questions"))
        let withoutSpeech = try XCTUnwrap(review.coachingPrompt(selection: [laterAnswer.id], includeCandidateSpeech: false))
        XCTAssertFalse(withoutSpeech.contains("We checked the comparison suite."))
    }

    func testCoachingRejectsOversizedSelectionWithoutLimitingExport() throws {
        let review = InterviewReview(items: (1...InterviewReview.coachingLimit + 1).map {
            ReviewItem(question: "Prompt \($0)", suggestion: "")
        })
        let all = Set(review.items.map(\.id))
        XCTAssertNil(review.coachingPrompt(selection: all, includeCandidateSpeech: false))
        let allowed = Set(review.items.dropFirst().map(\.id))
        let prompt = try XCTUnwrap(review.coachingPrompt(selection: allowed, includeCandidateSpeech: false))
        XCTAssertTrue(prompt.contains("Prompt \(review.items.count)"))
        XCTAssertTrue(review.exportText(selection: all).contains("Prompt \(review.items.count)"))
    }

    @MainActor
    func testMockFollowUpIsBasedOnSubmittedAnswerAndCoachingIsSaved() async throws {
        let server = try PracticeFixture()
        let url = try await server.start()
        defer { server.stop() }
        let practice = PracticeSession(channel: AnswerChannel {
            let socket = URLSession.shared.webSocketTask(with: url)
            socket.resume()
            return socket
        })
        practice.readAloud = false
        practice.start(round: .hr, role: "Data Platform Engineer", job: "PostgreSQL migration ownership",
                       language: "Python", dialect: "PostgreSQL")
        try await waitForQuestion(in: practice, containing: "migration")
        practice.submit("I wrote data validation checks for the orders table.")
        try await waitForQuestion(in: practice, containing: "orders table")
        let review = try XCTUnwrap(practice.finish())
        XCTAssertTrue(review.isPractice)
        XCTAssertEqual(review.items.count, 1)
        XCTAssertEqual(review.items.first?.candidateAnswer, "I wrote data validation checks for the orders table.")
        XCTAssertEqual(review.items.first?.suggestion, "Explain how the checks affected the cutover.")
    }

    @MainActor
    func testMockAutomaticallyPublishesOneCompleteSnapshot() async throws {
        let server = try PracticeFixture()
        let url = try await server.start()
        defer { server.stop() }
        let practice = PracticeSession(channel: AnswerChannel {
            let socket = URLSession.shared.webSocketTask(with: url)
            socket.resume()
            return socket
        })
        practice.readAloud = false
        var snapshots: [InterviewReview] = []
        practice.onReview = { snapshots.append($0) }
        practice.start(round: .hr, role: "Data Platform Engineer", job: "PostgreSQL migration ownership",
                       language: "Python", dialect: "PostgreSQL")
        try await waitForQuestion(in: practice, containing: "migration")
        practice.submit("I wrote data validation checks for the orders table.")
        try await waitForQuestion(in: practice, containing: "orders table")
        practice.submit("I compared row counts in each database.")
        try await waitForQuestion(in: practice, containing: "cutover")
        practice.submit("I verified the latest writes.")
        try await waitForQuestion(in: practice, containing: "rollback")
        practice.submit("I had a verified backup ready.")
        for _ in 0..<65 where snapshots.isEmpty {
            try await Task.sleep(for: .milliseconds(40))
        }

        let snapshot = try XCTUnwrap(snapshots.first)
        XCTAssertEqual(practice.state, .finished)
        XCTAssertEqual(snapshot.items.count, practice.questionLimit)
        XCTAssertEqual(snapshot.items.last?.suggestion, "Explain how you checked the backup.")
        XCTAssertEqual(practice.finish(), snapshot)
        XCTAssertEqual(snapshots.count, 1)
    }

    @MainActor
    func testLeavingMockPreservesSubmittedAnswerBeforeFeedbackArrives() async throws {
        let server = try PracticeFixture()
        let url = try await server.start()
        defer { server.stop() }
        let practice = PracticeSession(channel: AnswerChannel {
            let socket = URLSession.shared.webSocketTask(with: url)
            socket.resume()
            return socket
        })
        practice.readAloud = false
        var snapshots: [InterviewReview] = []
        practice.onReview = { snapshots.append($0) }
        practice.start(round: .hr, role: "Data Platform Engineer", job: "PostgreSQL migration ownership",
                       language: "Python", dialect: "PostgreSQL")
        try await waitForQuestion(in: practice, containing: "migration")
        practice.submit("I wrote data validation checks for the orders table.")

        let snapshot = try XCTUnwrap(practice.finish())
        XCTAssertEqual(snapshot.items.count, 1)
        XCTAssertEqual(snapshot.items[0].candidateAnswer, "I wrote data validation checks for the orders table.")
        XCTAssertTrue(snapshot.items[0].suggestion.isEmpty)
        XCTAssertEqual(practice.finish(), snapshot)
        XCTAssertEqual(snapshots, [snapshot])
    }

    @MainActor
    private func waitForQuestion(in practice: PracticeSession, containing text: String) async throws {
        for _ in 0..<65 {
            if practice.state == .answering && practice.currentQuestion.contains(text) { return }
            if !practice.issue.isEmpty { throw CueError(practice.issue) }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTFail("Expected mock question containing \(text)")
        throw CueError("Mock interview test timed out")
    }
}

private final class PracticeFixture {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "CueDesk.tests.practice")
    private var connections: [NWConnection] = []
    private var started = false

    init() throws {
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
                    if let port = self.listener.port {
                        continuation.resume(returning: URL(string: "ws://127.0.0.1:\(port.rawValue)")!)
                    } else {
                        continuation.resume(throwing: CueError("No test listening port"))
                    }
                case .failed(let error):
                    self.started = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { connection in
                self.connections.append(connection)
                connection.start(queue: self.queue)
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
            self.connections.forEach { $0.cancel() }
            self.connections.removeAll()
        }
    }

    private func receive(_ connection: NWConnection, nextEvent: Int = 1) {
        connection.receiveMessage { data, _, _, error in
            guard error == nil, let data,
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            var event = nextEvent
            switch message["type"] as? String {
            case "conversation_initiation_client_data":
                self.send(["type": "conversation_initiation_metadata"], to: connection)
            case "user_message":
                guard let id = message["id"] as? String, let prompt = message["text"] as? String else { return }
                let reply: [String: Any]
                if event == 1 && prompt.contains("Data Platform Engineer") && prompt.contains("PostgreSQL migration ownership")
                    && prompt.contains("Round: HR") {
                    reply = ["question": "Tell me about a migration you owned.", "feedback": NSNull()]
                } else if event == 2 && prompt.contains("I wrote data validation checks for the orders table.") {
                    reply = ["question": "How did you validate the orders table?", "feedback": "Explain how the checks affected the cutover."]
                } else if event == 3 && prompt.contains("I compared row counts in each database.") {
                    reply = ["question": "What did you check before cutover?", "feedback": "Mention the comparison interval."]
                } else if event == 4 && prompt.contains("I verified the latest writes.") {
                    reply = ["question": "What was the rollback plan?", "feedback": "Explain which writes you checked."]
                } else if event == 5 && prompt.contains("I had a verified backup ready.") {
                    reply = ["question": NSNull(), "feedback": "Explain how you checked the backup."]
                } else {
                    reply = ["question": NSNull(), "feedback": NSNull()]
                }
                if let encoded = try? JSONSerialization.data(withJSONObject: reply) {
                    self.send(["type": "agent_response", "agent_response_event": [
                        "agent_response": String(decoding: encoded, as: UTF8.self),
                        "response_id": "mock-\(event)", "event_id": event, "in_response_to_ids": [id]
                    ]], to: connection)
                }
                event += 1
            default:
                break
            }
            self.receive(connection, nextEvent: event)
        }
    }

    private func send(_ message: [String: Any], to connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "practice",
                                                   metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: try? JSONSerialization.data(withJSONObject: message), contentContext: context,
                        isComplete: true, completion: .idempotent)
    }
}
