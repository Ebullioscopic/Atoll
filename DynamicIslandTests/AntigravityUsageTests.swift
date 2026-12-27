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

    // MARK: - agy CLI

    private let cliUsage = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.75,"reset_time":"2026-12-30T10:36:14Z"},{"id":"gemini-5h","window":"5h","remaining_fraction":0.25,"reset_time":"2026-12-28T01:51:59Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":1},{"id":"3p-5h","window":"5h","remaining_fraction":1}]}]}}}"#

    private func writeCLI(_ body: String) throws -> URL {
        let url = directory.appendingPathComponent("agy")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    func testReadsQuotaFromCLI() async throws {
        let cli = try writeCLI("[ \"$*\" = 'usage --output-format json' ] || exit 2\ncat <<'JSON'\n\(cliUsage)\nJSON")
        let result = await AntigravityUsageProvider().fetchFromCLI(executable: cli, now: Date())
        let snapshot = try XCTUnwrap(result)
        XCTAssertEqual(snapshot.sessionLimit?.used, 75)
        XCTAssertEqual(snapshot.weekLimit?.used, 25)
        XCTAssertEqual(snapshot.sessionLimit?.resetsAt, ISO8601DateFormatter().date(from: "2026-12-28T01:51:59Z"))
        XCTAssertEqual(snapshot.models.filter { $0.pool == "gemini" }.count, 2)
        XCTAssertEqual(snapshot.models.filter { $0.pool == "claude" }.count, 2)
    }

    func testCLIBucketWithoutFractionIsUnknown() throws {
        let json = #"{"command":{"data":{"groups":[{"buckets":[{"id":"gemini-5h","reset_time":"2026-12-28T01:51:59Z"},{"id":"gemini-weekly","remaining_fraction":0,"reset_time":"2026-12-30T10:36:14Z"}]}]}}}"#
        let snapshot = try XCTUnwrap(AntigravityUsageProvider().parseCLIUsage(Data(json.utf8), now: Date()))
        XCTAssertNil(snapshot.sessionLimit)
        XCTAssertEqual(snapshot.weekLimit?.used, 100)
    }

    func testCLIFailuresGiveNoSnapshot() async throws {
        let provider = AntigravityUsageProvider()
        for body in ["exit 1", "echo 'not json'", #"echo '{"command":{"data":{"groups":[]}}}'"#] {
            let snapshot = await provider.fetchFromCLI(executable: try writeCLI(body), now: Date())
            XCTAssertNil(snapshot, body)
        }
        let missing = await provider.fetchFromCLI(executable: directory.appendingPathComponent("missing"), now: Date())
        XCTAssertNil(missing)
    }

    func testStalledCLIIsStopped() async throws {
        let started = Date()
        let snapshot = await AntigravityUsageProvider().fetchFromCLI(executable: try writeCLI("exec sleep 30"), now: Date(), timeout: 0.5)
        XCTAssertNil(snapshot)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testCLILeavingAHelperRunningDoesNotBlock() async throws {
        let started = Date()
        let pidFile = directory.appendingPathComponent("helper.pid")
        defer {
            if let pid = (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap({ Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
                kill(pid, SIGKILL)
            }
        }
        let cli = try writeCLI("sleep 20 &\necho $! > '\(pidFile.path)'\ncat <<'JSON'\n\(cliUsage)\nJSON")
        let snapshot = await AntigravityUsageProvider().fetchFromCLI(executable: cli, now: Date())
        XCTAssertNotNil(snapshot)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }
}
