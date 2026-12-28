import Foundation
import XCTest
@testable import Atoll

final class AntigravityUsageTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private let command = "/Applications/Antigravity.app/Contents/Resources/bin/language_server --https_server_port 0 --http_server_port 0 --app_data_dir antigravity"

    private func writeManifest(port: Int, token: String, modified: Date = Date()) throws {
        let url = directory.appendingPathComponent("hub_\(port).json")
        let json = #"{"pid":1,"httpsPort":0,"httpPort":\#(port),"lsVersion":"2.42.0","csrfToken":"\#(token)","subclientType":"hub"}"#
        try Data(json.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    private func discover(_ command: String, listening: [Int]) -> AntigravityUsageProvider.LSDiscovery? {
        AntigravityUsageProvider.parseLanguageServerCommand(command, fallbackPorts: listening, hubManifestDirectory: directory)
    }

    func testReadsTokenFromHubManifestWhenCommandLineHasNone() throws {
        try writeManifest(port: 62628, token: "hub-token")
        let discovery = try XCTUnwrap(discover(command, listening: [62600, 62601, 62628]))
        XCTAssertEqual(discovery.csrf, "hub-token")
        XCTAssertEqual(discovery.httpPort, 62628)
        XCTAssertEqual(discovery.ports, [62600, 62601])
    }

    func testCommandLineTokenTakesPrecedence() throws {
        try writeManifest(port: 62628, token: "hub-token")
        let discovery = try XCTUnwrap(discover(command + " --csrf_token argv-token", listening: [62600, 62628]))
        XCTAssertEqual(discovery.csrf, "argv-token")
        XCTAssertNil(discovery.httpPort)
        XCTAssertEqual(discovery.ports, [62600, 62628])
    }

    func testIgnoresManifestsForPortsTheServerIsNotListeningOn() throws {
        try writeManifest(port: 50000, token: "stale-token")
        XCTAssertNil(discover(command, listening: [62600]))
        try writeManifest(port: 62600, token: "live-token", modified: Date(timeIntervalSinceNow: -60))
        XCTAssertEqual(discover(command, listening: [62600])?.csrf, "live-token")
    }

    func testPrefersTheMostRecentManifest() throws {
        try writeManifest(port: 62600, token: "older", modified: Date(timeIntervalSinceNow: -60))
        try writeManifest(port: 62601, token: "newer")
        XCTAssertEqual(discover(command, listening: [62600, 62601])?.csrf, "newer")
    }

    func testMissingOrInvalidManifestLeavesServerUndiscovered() throws {
        XCTAssertNil(discover(command, listening: [62600]))
        try Data("not json".utf8).write(to: directory.appendingPathComponent("hub_62600.json"))
        XCTAssertNil(discover(command, listening: [62600]))
        try writeManifest(port: 62600, token: "")
        XCTAssertNil(discover(command, listening: [62600]))
    }

    func testParsesUserStatusEmailPlanAndModelIds() throws {
        let json = """
        {
          "userStatus": {
            "email": " user@example.com ",
            "userTier": { "name": "Google AI Ultra" },
            "planStatus": { "planInfo": { "planName": "Pro" } },
            "cascadeModelConfigData": {
              "clientModelConfigs": [
                { "modelOrAlias": { "model": "MODEL_PLACEHOLDER_M1" }, "modelId": "gemini-3.7-flash-high" }
              ]
            }
          }
        }
        """
        let info = AntigravityUsageProvider.parseUserStatusInfo(from: Data(json.utf8))
        XCTAssertEqual(info.email, "user@example.com")
        XCTAssertEqual(info.plan, "Google AI Ultra")
        XCTAssertEqual(info.modelIds, ["MODEL_PLACEHOLDER_M1": "gemini-3.7-flash-high"])
    }

    func testParseUserStatusFallsBackToPlanInfoWhenTierNameMissing() throws {
        let json = """
        {
          "userStatus": {
            "email": "dev@example.com",
            "planStatus": { "planInfo": { "planName": "Pro" } }
          }
        }
        """
        let info = AntigravityUsageProvider.parseUserStatusInfo(from: Data(json.utf8))
        XCTAssertEqual(info.email, "dev@example.com")
        XCTAssertEqual(info.plan, "Pro")
    }
}
