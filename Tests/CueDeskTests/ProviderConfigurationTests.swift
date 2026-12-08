import Foundation
import XCTest
@testable import CueDesk

final class ProviderConfigurationTests: XCTestCase {
    func testEnvironmentFileRoundTripAndPermissions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("providers.env")
        let store = ProviderConfigurationStore(fileURL: file)
        let configuration = try ProviderConfiguration.validated(
            apiKey: "eleven-fixture", agentID: "agent-fixture", answerProvider: .fireworks,
            fireworksAPIKey: "fireworks-fixture=", fireworksModel: ProviderConfiguration.defaultFireworksModel
        )
        XCTAssertTrue(try store.load().isEmpty)
        try store.save(configuration)
        XCTAssertEqual(try store.load(), configuration)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        try store.save(ProviderConfiguration())
        XCTAssertTrue(try store.load().isEmpty)
    }

    func testTrimsEnteredSettingsAndKeepsOptionalFieldsOptional() throws {
        let value = try ProviderConfiguration.validated(apiKey: " fixture-key\n", agentID: " agent_test-1 ")
        XCTAssertEqual(value.apiKey, "fixture-key")
        XCTAssertEqual(value.agentID, "agent_test-1")
        XCTAssertTrue(try ProviderConfiguration.validated(apiKey: "", agentID: "").isEmpty)
    }

    func testRejectsInternalWhitespaceAndInvalidAgentIDs() {
        XCTAssertThrowsError(try ProviderConfiguration.validated(apiKey: "two words", agentID: ""))
        XCTAssertThrowsError(try ProviderConfiguration.validated(apiKey: "", agentID: "agent?key=fixture"))
    }
}
