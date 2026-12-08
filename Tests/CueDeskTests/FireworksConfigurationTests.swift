import Foundation
import XCTest
@testable import CueDesk

final class FireworksConfigurationTests: XCTestCase {
    func testLegacyElevenLabsConfigurationDecodesWithoutFireworksSettings() throws {
        let data = Data(#"{"apiKey":"transcription-fixture","agentID":"agent_fixture"}"#.utf8)
        let configuration = try JSONDecoder().decode(ProviderConfiguration.self, from: data)

        XCTAssertEqual(configuration.apiKey, "transcription-fixture")
        XCTAssertEqual(configuration.agentID, "agent_fixture")
        XCTAssertNil(configuration.answerProvider)
        XCTAssertNil(configuration.fireworksAPIKey)
        XCTAssertNil(configuration.fireworksModel)
        XCTAssertEqual(configuration.selectedAnswerProvider(environment: [:]), .elevenLabs)
    }

    func testExplicitSelectionWinsOverExistingCredentials() throws {
        let environment = ["FIREWORKS_API_KEY": "managed-fixture"]
        let elevenLabs = try ProviderConfiguration.validated(
            apiKey: "",
            agentID: "",
            answerProvider: .elevenLabs,
            fireworksAPIKey: "saved-fireworks-fixture"
        )
        let fireworks = try ProviderConfiguration.validated(apiKey: "", agentID: "", answerProvider: .fireworks)

        XCTAssertEqual(elevenLabs.selectedAnswerProvider(environment: environment), .elevenLabs)
        XCTAssertEqual(fireworks.selectedAnswerProvider(environment: [:]), .fireworks)
    }

    func testFireworksCredentialSelectsFireworksWhenProviderIsUnspecified() throws {
        let configuration = ProviderConfiguration()
        let saved = try ProviderConfiguration.validated(apiKey: "", agentID: "", fireworksAPIKey: "saved-fireworks-fixture")

        XCTAssertEqual(configuration.selectedAnswerProvider(environment: ["FIREWORKS_API_KEY": "managed-fixture"]), .fireworks)
        XCTAssertEqual(configuration.selectedAnswerProvider(environment: ["FIREWORKS_API_KEY": " \n "]), .elevenLabs)
        XCTAssertEqual(saved.selectedAnswerProvider(environment: [:]), .fireworks)
    }

    func testAllowsCatalogModelAndDeploymentPaths() throws {
        for path in [ProviderConfiguration.defaultFireworksModel, "accounts/team-fixture/deployments/fast-answer"] {
            let configuration = try ProviderConfiguration.validated(
                apiKey: "",
                agentID: "",
                answerProvider: .fireworks,
                fireworksModel: " \(path) "
            )
            XCTAssertEqual(configuration.fireworksModel, path)
        }
    }

    func testRejectsUnrelatedPathsAndFullURLs() {
        for path in [
            "glm-5p3-flash",
            "https://example.com/accounts/fixture/models/one",
            "accounts/fixture/models/../one",
            "accounts/fixture/models/one?extra=yes",
            "accounts/fixture/secrets/one",
        ] {
            XCTAssertThrowsError(
                try ProviderConfiguration.validated(apiKey: "", agentID: "", answerProvider: .fireworks, fireworksModel: path),
                path
            )
        }
    }

    func testSerializesNamesExpectedByLocalHelper() throws {
        let configuration = try ProviderConfiguration.validated(
            apiKey: "transcription-fixture",
            agentID: "agent_fixture",
            answerProvider: .fireworks,
            fireworksAPIKey: "fireworks-fixture",
            fireworksModel: ProviderConfiguration.defaultFireworksModel
        )
        let data = try JSONEncoder().encode(configuration)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])

        XCTAssertEqual(object["answerProvider"], "fireworks")
        XCTAssertEqual(object["fireworksAPIKey"], "fireworks-fixture")
        XCTAssertEqual(object["fireworksModel"], ProviderConfiguration.defaultFireworksModel)
        XCTAssertEqual(object["apiKey"], "transcription-fixture")
        XCTAssertEqual(object["agentID"], "agent_fixture")
    }
}
