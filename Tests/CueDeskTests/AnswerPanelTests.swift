import AppKit
import XCTest
@testable import CueDesk

final class AnswerPanelTests: XCTestCase {
    func testDepthKeepsOpeningAndPointsSeparateFromCode() {
        let codeFence = String(repeating: "\u{60}", count: 3)
        let text = """
        I’d start with a hash map. That keeps lookups fast.

        - **Trade-off:** It uses more memory.
        - **Clarification:** Can customer IDs repeat?

        \(codeFence)sql
        SELECT 1;
        \(codeFence)
        """
        let answer = AnswerPresentation(text)
        XCTAssertEqual(answer.blocks(at: .opening), [.opening("I’d start with a hash map.")])
        XCTAssertEqual(answer.blocks(at: .points).count, 2)
        XCTAssertEqual(answer.blocks(at: .detailed).last, .code(language: "sql", text: "SELECT 1;"))
        XCTAssertEqual(answer.notes.map(\.kind), [.clarification])
    }

    func testEvidenceOnlyReceivesSourceLabelWhenTheExcerptMatches() {
        let answer = AnswerPresentation("""
            - **Evidence:** “Lowered the median review time to 20 minutes.”
            - **Evidence:** “Managed a team of 17 engineers.”
            - **Assumption:** IDs are unique.
            """)
        let resume = CandidateEvidenceSource(name: "Résumé", text: "Lowered the median review time to 20 minutes.\nBuilt a review dashboard.")
        let story = CandidateEvidenceSource(name: "Review tooling", text: "Action: Built a review dashboard.")
        XCTAssertEqual(answer.notes[0].source(in: [resume, story]), "Résumé")
        XCTAssertNil(answer.notes[1].source(in: [resume, story]))
        XCTAssertNil(answer.notes[2].source(in: [resume, story]))
    }

    func testSQLHighlightingPreservesSnippetAndTreatsQuotedKeywordsAsStrings() {
        let input = "SELECT 'from', 42 -- where\nFROM calls;"
        let tokens = CodeHighlighting.tokens(input, language: "SQL")
        XCTAssertEqual(tokens.map(\.text).joined(), input)
        XCTAssertEqual(tokens.filter { $0.kind == .keyword }.map(\.text), ["SELECT", "FROM"])
        XCTAssertEqual(tokens.filter { $0.kind == .string }.map(\.text), ["'from'"])
        XCTAssertEqual(tokens.filter { $0.kind == .comment }.map(\.text), ["-- where"])
    }

    @MainActor func testLocalOCRReadsAnImageWithoutScreenAccess() async throws {
        let image = NSImage(size: NSSize(width: 1100, height: 260), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("Explain the SQL join" as NSString).draw(at: NSPoint(x: 32, y: 150), withAttributes: [
                .font: NSFont.systemFont(ofSize: 52, weight: .semibold),
                .foregroundColor: NSColor.black
            ])
            ("Use an example" as NSString).draw(at: NSPoint(x: 32, y: 60), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 48, weight: .regular),
                .foregroundColor: NSColor.black
            ])
            return true
        }
        let data = try XCTUnwrap(image.tiffRepresentation)
        let result = try await PromptOCR.readImage(data)
        XCTAssertEqual(result.lowercased(), "explain the sql join\nuse an example")
    }
}
