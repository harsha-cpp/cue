import XCTest
import AppKit
import PDFKit
@testable import CueDesk

final class InterviewTests: XCTestCase {
    func testQuestionsAndConversationalNoise() {
        let requests = [
            "Walk me through your last project", "Given this table, write a SQL query",
            "What if it were sorted?", "Explain joins", "And how would you scale that",
            "A concrete example, please.", "Your biggest challenge on that project.",
            "Talk through the trade-offs.", "Take me through your reasoning.",
            "I’d like you to outline the rollout.", "And if it times out?",
            "Could you explain why the screen becomes unresponsive?", "Any questions for me?",
            "Yeah, I, I, I can run the API right now.", "I’ll explain the event loop."
        ]
        for text in requests { XCTAssertEqual(InterviewSpeech.classify(text), .request, text) }

        let nonRequests = [
            "Good morning", "Can you hear me now?", "I know how it works.", "Thanks for joining us.",
            "Shall I share my screen?", "Can you see my screen?", "Do you see what I’m sharing?",
            "Does that make sense?", "Can you hear us?", "Could you unmute yourself?",
            "She asked what the deadline was?", "Let's say the service has two replicas.",
            "We have three replicas.", "How would you", "Walk me through…",
            "I can show you my screen now.", "I can run it right now.", "Are you asking about APIs?"
        ]
        for text in nonRequests { XCTAssertNotEqual(InterviewSpeech.classify(text), .request, text) }
    }

    func testQuestionAssemblyPreservesConstraintsAndSkipsChatter() {
        let now = Date()
        var detector = QuestionDetection()
        XCTAssertTrue(detector.append("Can you see my screen? Given two tables with duplicate keys.", at: now))
        XCTAssertNil(detector.takeQuestion(at: now))
        XCTAssertTrue(detector.append("How would you", at: now.addingTimeInterval(1)))
        XCTAssertNil(detector.takeQuestion(at: now.addingTimeInterval(1)))
        XCTAssertTrue(detector.append("avoid counting orders twice?", at: now.addingTimeInterval(2)))
        XCTAssertFalse(detector.append("Avoid counting orders twice.", at: now.addingTimeInterval(2.2)))
        XCTAssertEqual(detector.takeQuestion(at: now.addingTimeInterval(2.3)),
                       "Given two tables with duplicate keys. How would you avoid counting orders twice?")

        XCTAssertTrue(detector.append("You have a list of transactions.", at: now.addingTimeInterval(10)))
        XCTAssertNil(detector.takeQuestion(at: now.addingTimeInterval(10)))
        XCTAssertTrue(detector.append("A concrete example, please.", at: now.addingTimeInterval(21)))
        XCTAssertEqual(detector.takeQuestion(at: now.addingTimeInterval(21)), "A concrete example, please.")
    }

    func testAnswerLayoutPreservesOpeningBulletsAndCodeWhenStreaming() {
        let prefix = "I’d use an index.\n\n- **Reason:** Fewer page reads.\n-"
        let answer = prefix + " **Trade-off:** More work on writes.\n\n"
            + "```sql\nSELECT *\n  FROM orders;\n``"
        XCTAssertEqual(AnswerLayout.blocks(in: prefix), [
            .opening("I’d use an index."), .point(marker: "•", text: "**Reason:** Fewer page reads.")
        ])
        XCTAssertEqual(AnswerLayout.blocks(in: answer), [
            .opening("I’d use an index."), .point(marker: "•", text: "**Reason:** Fewer page reads."),
            .point(marker: "•", text: "**Trade-off:** More work on writes."),
            .code(language: "sql", text: "SELECT *\n  FROM orders;")
        ])
        XCTAssertEqual(AnswerLayout.blocks(in: "1. First\n2. Second"),
                       [.point(marker: "1.", text: "First"), .point(marker: "2.", text: "Second")])
    }

    func testQuestionAssemblyRetainsPlainConstraintsInSameUtterance() {
        let questions = [
            "Usernames are case-insensitive. How would you check whether a username is already taken?",
            "The event stream can deliver the same message twice. How would you keep the count correct?",
            "Return just one row per customer. Show me how you’d write the query.",
            "How would you find a duplicate? The input fits in memory. You cannot modify the array."
        ]
        for question in questions {
            var detector = QuestionDetection()
            XCTAssertTrue(detector.append("Can you see my screen? " + question))
            XCTAssertEqual(detector.takeQuestion(), question)
        }
    }

    func testTranscriptionActivitySeparatesQuietFromStalledAudio() {
        var activity = TranscriptionActivity()
        XCTAssertFalse(activity.record(samples: 16_000 * 30, audible: false))
        XCTAssertFalse(activity.record(samples: 16_000 * 7, audible: true))
        XCTAssertFalse(activity.record(samples: 16_000 * 2, audible: false))
        XCTAssertFalse(activity.record(samples: 16_000 * 7, audible: true))
        XCTAssertTrue(activity.record(samples: 16_000, audible: true))
    }

    func testBoundedDocumentContextAndFollowUp() {
        let resume = Attachment(name: "Resume", text: String(repeating: "Background experience\n", count: 500) + "Reduced database latency with indexes")
        let earlier = AnswerCard(question: "How do indexes work?", answer: "AI suggestion", round: .technical)
        let prompt = Interview.prompt(question: "What about indexes on writes?", round: .technical, history: [earlier], resume: resume, job: .init())
        XCTAssertTrue(prompt.contains("Reduced database latency"))
        XCTAssertTrue(prompt.contains("Prior AI suggestion: AI suggestion"))
        XCTAssertTrue(prompt.contains("Current interview input: What about indexes on writes?"))
        XCTAssertTrue(prompt.contains("infer the most specific subject and explain it directly"))
        XCTAssertTrue(prompt.contains("An API defines how software components communicate."))
        XCTAssertLessThan(prompt.count, 9000)
        XCTAssertTrue(prompt.contains("zero to three short Markdown bullets"))
        XCTAssertTrue(prompt.contains("schema and dialect"))
        let behavioral = Interview.prompt(question: "Tell me about a project", round: .hr, history: [],
                                          resume: .init(), job: .init())
        XCTAssertTrue(behavioral.contains("natural first-person"))
        XCTAssertTrue(behavioral.contains("Use numbers only when supplied"))
    }

    @MainActor func testDocumentFormats() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let message = "Worked on database reliability."
        let plain = directory.appendingPathComponent("resume.txt")
        try message.write(to: plain, atomically: true, encoding: .utf8)
        XCTAssertEqual(try Attachment.read(plain).text, message)
        let word = directory.appendingPathComponent("resume.docx")
        let attributed = NSAttributedString(string: message)
        try attributed.data(from: NSRange(location: 0, length: attributed.length),
                            documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: word)
        XCTAssertEqual(try Attachment.read(word).text, message)
        let pdf = directory.appendingPathComponent("job.pdf")
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        var bounds = CGRect(x: 0, y: 0, width: 450, height: 160)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: message, attributes: [.font: NSFont.systemFont(ofSize: 15)]))
        context.textPosition = CGPoint(x: 12, y: 60)
        CTLineDraw(line, context)
        context.endPDFPage(); context.closePDF()
        try (data as Data).write(to: pdf)
        XCTAssertEqual(try Attachment.read(pdf).text, message)
    }

    @MainActor func testSessionInterruptionAndClear() async throws {
        let session = Session()
        session.resume = Attachment(name: "Test", text: "Candidate context")
        session.sample()
        XCTAssertEqual(session.cards.count, 1)
        session.pause()
        let frozen = session.cards.last?.answer
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(session.cards.last?.answer, frozen)
        session.start()
        session.round = .hr
        session.nextSample()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(session.cards.last?.round, .hr)
        XCTAssertFalse(session.cards.last!.answer.isEmpty)
        session.regenerate()
        XCTAssertEqual(session.cards.count, 2)
        session.stop()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertTrue(session.cards.isEmpty)
        XCTAssertTrue(session.transcript.isEmpty)
        XCTAssertTrue(session.resume.text.isEmpty)
    }

    @MainActor func testDuplicateCommitsAndJoinedConstraints() async throws {
        let session = Session(questionQuietInterval: .milliseconds(250))
        session.sample()
        session.commit("How would you aggregate orders")
        session.commit("How would you aggregate orders")
        session.commit("when there are duplicate rows?")
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(session.cards.count, 2)
        XCTAssertEqual(session.cards.last?.question, "How would you aggregate orders when there are duplicate rows?")
        XCTAssertEqual(session.transcript.count, 3)
        session.stop()
    }

    @MainActor func testRegeneratingASampleKeepsItsOriginalQuestionAndAnswerPair() async throws {
        let session = Session()
        session.sample()
        defer { session.stop() }
        let original = try XCTUnwrap(session.cards.first)
        session.round = .hr
        session.regenerate()
        for _ in 0..<60 {
            if session.cards.first?.status == .complete { break }
            try await Task.sleep(for: .milliseconds(35))
        }
        let current = try XCTUnwrap(session.cards.first)
        XCTAssertEqual(current.id, original.id)
        XCTAssertEqual(current.question, original.question)
        XCTAssertEqual(current.round, .technical)
        XCTAssertTrue(current.answer.contains("set"))
        XCTAssertEqual(current.status, .complete)
    }
}
