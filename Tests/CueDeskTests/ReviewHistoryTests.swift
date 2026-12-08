import Foundation
import XCTest
@testable import CueDesk

final class ReviewHistoryTests: XCTestCase {
    @MainActor
    func testReviewPersistsOnlyAfterAnExplicitSaveAndReopensIntact() throws {
        let url = temporaryLibraryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let workspace = InterviewWorkspace(libraryURL: url)
        let question = ReviewItem(question: "How did you prove the migration worked?",
                                  suggestion: "Explain rollback confidence.",
                                  candidateSpeech: ["I compared every account."],
                                  candidateAnswer: "I reconciled balances.",
                                  notes: "Add the verification window.")
        let snapshot = InterviewReview(items: [question], isPractice: true)
        workspace.review = snapshot

        XCTAssertTrue(InterviewWorkspace(libraryURL: url).history.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        let saved = try XCTUnwrap(workspace.saveReviewToHistory(snapshot, title: "  Migration rehearsal  ",
                                                              expectedRevision: nil))
        let reloaded = InterviewWorkspace(libraryURL: url)
        XCTAssertEqual(reloaded.history, [saved])
        XCTAssertNil(reloaded.review)
        XCTAssertEqual(saved.title, "Migration rehearsal")
        XCTAssertEqual(saved.id, snapshot.id)
        XCTAssertTrue(reloaded.openSavedReview(saved.id))
        XCTAssertEqual(reloaded.review, snapshot)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    @MainActor
    func testHistorySearchMatchesAcrossTitlesQuestionsAndNotesAndOrdersByCompletion() throws {
        let workspace = InterviewWorkspace(libraryURL: nil)
        let earlier = Date(timeIntervalSinceReferenceDate: 10)
        let later = earlier.addingTimeInterval(3600)
        let hr = InterviewReview(items: [ReviewItem(question: "Describe a difficult decision.", suggestion: "",
                                                    notes: "Mention the trade-off.")],
                                 isPractice: true, completedAt: earlier)
        let technical = InterviewReview(items: [ReviewItem(question: "How does isolation work?", suggestion: "",
                                                           notes: "Rehearse snapshot visibility.")],
                                        completedAt: later)

        _ = try XCTUnwrap(workspace.saveReviewToHistory(technical, title: "Database round", expectedRevision: nil))
        _ = try XCTUnwrap(workspace.saveReviewToHistory(hr, title: "Leadership résumé", expectedRevision: nil))

        XCTAssertEqual(workspace.searchHistory("  ").map(\.id), [technical.id, hr.id])
        XCTAssertEqual(workspace.searchHistory("RESUME decision trade-off").map(\.id), [hr.id])
        XCTAssertEqual(workspace.searchHistory("isolation visibility").map(\.id), [technical.id])
        XCTAssertTrue(workspace.searchHistory("isolation leadership").isEmpty)
    }

    @MainActor
    func testOlderWorkspaceLibraryCanSaveHistoryWithoutChangingStoriesOrProfiles() throws {
        let url = temporaryLibraryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let oldWorkspace = InterviewWorkspace(libraryURL: url)
        let session = Session()
        let story = InterviewStory(title: "Cutover", action: "Reconciled duplicate records")
        XCTAssertTrue(oldWorkspace.saveStory(story, to: session))
        oldWorkspace.selectStory(story, enabled: true, session: session)
        oldWorkspace.saveProfile(name: "Backend round", replacing: nil, session: session)
        let prior = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertNil(prior["history"])

        let current = InterviewWorkspace(libraryURL: url)
        let review = InterviewReview(items: [ReviewItem(question: "How was the cutover?", suggestion: "")])
        _ = try XCTUnwrap(current.saveReviewToHistory(review, title: "Technical", expectedRevision: nil))

        let reloaded = InterviewWorkspace(libraryURL: url)
        XCTAssertEqual(reloaded.stories, [story])
        XCTAssertEqual(reloaded.profiles.map(\.name), ["Backend round"])
        XCTAssertEqual(reloaded.profiles.first?.context.stories, [story])
        XCTAssertEqual(reloaded.history.first?.review, review)
    }

    @MainActor
    func testHistorySavesMergeAcrossWindowsAndRejectStaleEditsAndDeletes() throws {
        let url = temporaryLibraryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = InterviewWorkspace(libraryURL: url)
        let second = InterviewWorkspace(libraryURL: url)
        var alpha = InterviewReview(items: [ReviewItem(question: "Describe the incident.", suggestion: "")])
        let beta = InterviewReview(items: [ReviewItem(question: "Describe the fix.", suggestion: "")])
        let original = try XCTUnwrap(first.saveReviewToHistory(alpha, title: "Incident", expectedRevision: nil))
        _ = try XCTUnwrap(second.saveReviewToHistory(beta, title: "Follow-up", expectedRevision: nil))

        alpha.items[0].notes = "Add response time."
        let revised = try XCTUnwrap(second.saveReviewToHistory(alpha, title: "Incident follow-up",
                                                              expectedRevision: original.revision))
        XCTAssertNotEqual(revised.revision, original.revision)
        XCTAssertNil(first.saveReviewToHistory(original.review, title: original.title,
                                               expectedRevision: original.revision))
        XCTAssertFalse(first.deleteSavedReview(original))
        XCTAssertTrue(first.openSavedReview(revised.id))
        XCTAssertEqual(first.review, alpha)

        XCTAssertTrue(first.deleteSavedReview(revised))
        XCTAssertNil(first.review)
        XCTAssertNil(second.saveReviewToHistory(alpha, title: revised.title, expectedRevision: revised.revision))
        XCTAssertEqual(InterviewWorkspace(libraryURL: url).history.map(\.id), [beta.id])
    }

    private func temporaryLibraryURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "library.json")
    }
}
