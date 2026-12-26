/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Network
import XCTest

@testable import Atoll

/// The peer check that keeps the extension RPC server local.
///
/// The listener is bound to loopback, so in practice nothing else should ever
/// reach this code — which is exactly why it is worth testing: a bug here would
/// only surface the day the bind changed.
@MainActor
final class ExtensionRPCServerTests: XCTestCase {
    private func endpoint(_ host: NWEndpoint.Host) -> NWEndpoint {
        .hostPort(host: host, port: 9_020)
    }

    func testLoopbackPeersAreAccepted() {
        XCTAssertTrue(ExtensionRPCServer.isLoopback(endpoint(.ipv4(.loopback))))
        XCTAssertTrue(ExtensionRPCServer.isLoopback(endpoint(.ipv6(.loopback))))
        XCTAssertTrue(ExtensionRPCServer.isLoopback(endpoint(.name("localhost", nil))))
    }

    /// The whole point of the fix: before it, this connection was served.
    func testALocalNetworkPeerIsRefused() {
        let lan = IPv4Address("192.168.1.105")!
        XCTAssertFalse(ExtensionRPCServer.isLoopback(endpoint(.ipv4(lan))))
    }

    /// `isLoopback` ignores the port, so the peer-check tests above stay green
    /// even if the listener binds the wrong one. This pins the binding itself.
    func testTheListenerIsPinnedToLoopbackOnTheRPCPort() {
        for host in ExtensionRPCServer.loopbackHosts {
            let endpoint = ExtensionRPCServer.requiredLocalEndpoint(for: host)
            guard case let .hostPort(boundHost, boundPort) = endpoint else {
                return XCTFail("expected a hostPort endpoint, got \(endpoint)")
            }
            XCTAssertEqual(boundPort, 9_020)
            XCTAssertTrue(
                ExtensionRPCServer.isLoopback(endpoint),
                "\(boundHost) is not a loopback address"
            )
        }
    }

    /// Binding one family only would silently drop clients that resolve
    /// `localhost` to the other.
    func testBothLoopbackFamiliesAreBound() {
        let hosts = ExtensionRPCServer.loopbackHosts.map(String.init(describing:))
        XCTAssertEqual(ExtensionRPCServer.loopbackHosts.count, 2, "both IPv4 and IPv6 must be bound")
        XCTAssertTrue(hosts.contains { $0.contains("127.0.0.1") }, "IPv4 loopback missing: \(hosts)")
        XCTAssertTrue(hosts.contains { $0.contains("::1") }, "IPv6 loopback missing: \(hosts)")
    }

    func testAPublicAddressIsRefused() {
        XCTAssertFalse(ExtensionRPCServer.isLoopback(endpoint(.ipv4(IPv4Address("93.184.216.34")!))))
        XCTAssertFalse(ExtensionRPCServer.isLoopback(endpoint(.ipv6(IPv6Address("2606:2800:220:1::1")!))))
    }

    /// A dual-stack socket reports an IPv4 peer as `::ffff:127.0.0.1`, which is
    /// loopback however little it looks like one. Rejecting it would break every
    /// IPv4 client the day the listener accepted them on an IPv6 socket.
    func testAnIPv4MappedLoopbackPeerIsAccepted() {
        let mapped = IPv6Address("::ffff:127.0.0.1")!
        XCTAssertTrue(ExtensionRPCServer.isLoopback(endpoint(.ipv6(mapped))))
    }

    /// The mirror image: a mapped *LAN* address must not sneak through on the
    /// strength of being IPv6-shaped.
    func testAnIPv4MappedLocalNetworkPeerIsRefused() {
        let mapped = IPv6Address("::ffff:192.168.1.105")!
        XCTAssertFalse(ExtensionRPCServer.isLoopback(endpoint(.ipv6(mapped))))
    }

    /// Anything not addressed by host and port — a Bonjour service, say — is not
    /// something this server should be answering.
    func testAServiceEndpointIsRefused() {
        let service = NWEndpoint.service(
            name: "Atoll", type: "_atoll._tcp", domain: "local", interface: nil
        )
        XCTAssertFalse(ExtensionRPCServer.isLoopback(service))
    }

    /// The naive version of this check was a string comparison, which would have
    /// accepted a hostname merely *containing* "localhost".
    func testALookalikeHostnameIsRefused() {
        XCTAssertFalse(ExtensionRPCServer.isLoopback(endpoint(.name("localhost.evil.example", nil))))
        XCTAssertFalse(ExtensionRPCServer.isLoopback(endpoint(.name("notlocalhost", nil))))
    }

    func testWebSocketHandshakeRejectsBrowserOriginHeader() {
        XCTAssertTrue(ExtensionRPCServer.shouldAcceptHandshake(headers: []))
        XCTAssertTrue(ExtensionRPCServer.shouldAcceptHandshake(headers: [(name: "User-Agent", value: "AtollClient/1.0")]))
        XCTAssertFalse(ExtensionRPCServer.shouldAcceptHandshake(headers: [(name: "Origin", value: "https://evil.example")]))
        XCTAssertFalse(ExtensionRPCServer.shouldAcceptHandshake(headers: [(name: "origin", value: "http://localhost:3000")]))
        XCTAssertFalse(ExtensionRPCServer.shouldAcceptHandshake(headers: [(name: "Origin", value: "null")]))
    }

    func testSanitizedUploadFileNameRejectsPathTraversal() {
        XCTAssertEqual(ExtensionRPCService.sanitizedUploadFileName("report.pdf"), "report.pdf")
        XCTAssertNil(ExtensionRPCService.sanitizedUploadFileName("../secret.txt"))
        XCTAssertNil(ExtensionRPCService.sanitizedUploadFileName("../../.ssh/authorized_keys"))
        XCTAssertNil(ExtensionRPCService.sanitizedUploadFileName("subdir/file.txt"))
        XCTAssertNil(ExtensionRPCService.sanitizedUploadFileName("..\\file.txt"))
        XCTAssertNil(ExtensionRPCService.sanitizedUploadFileName("."))
        XCTAssertNil(ExtensionRPCService.sanitizedUploadFileName(".."))
        XCTAssertNil(ExtensionRPCService.sanitizedUploadFileName("bad\0name.txt"))
        XCTAssertNil(ExtensionRPCService.sanitizedUploadFileName("   "))
    }

    func testRequestUserAuthorizationRequiresConsentAndExcludesFileSharingScope() {
        let testBundleID = "com.ebullioscopic.atoll.test.auth.\(UUID().uuidString)"
        let manager = ExtensionAuthorizationManager.shared
        defer { manager.removeEntry(bundleIdentifier: testBundleID) }

        let deniedEntry = manager.requestUserAuthorization(
            bundleIdentifier: testBundleID,
            appName: "Test Extension",
            promptHandler: { _, _ in false }
        )
        XCTAssertEqual(deniedEntry.status, .denied)
        XCTAssertFalse(deniedEntry.isAuthorized)

        manager.removeEntry(bundleIdentifier: testBundleID)
        let allowedEntry = manager.requestUserAuthorization(
            bundleIdentifier: testBundleID,
            appName: "Test Extension",
            promptHandler: { _, _ in true }
        )
        XCTAssertEqual(allowedEntry.status, .authorized)
        XCTAssertTrue(allowedEntry.isAuthorized)
        XCTAssertFalse(allowedEntry.allowedScopes.contains(.fileSharing))
        XCTAssertTrue(allowedEntry.allowedScopes.contains(.liveActivities))

        // A persisted .pending entry that previously held .fileSharing must have it stripped on approval.
        let legacyPendingID = "com.ebullioscopic.atoll.test.legacy.\(UUID().uuidString)"
        defer { manager.removeEntry(bundleIdentifier: legacyPendingID) }
        _ = manager.ensureEntryExists(bundleIdentifier: legacyPendingID, appName: "Legacy Pending")
        manager.updateAllowedScopes(
            bundleIdentifier: legacyPendingID,
            allowedScopes: Set(ExtensionPermissionScope.allCases)
        )
        let approvedLegacy = manager.requestUserAuthorization(
            bundleIdentifier: legacyPendingID,
            appName: "Legacy Pending",
            promptHandler: { _, _ in true }
        )
        XCTAssertEqual(approvedLegacy.status, .authorized)
        XCTAssertFalse(approvedLegacy.allowedScopes.contains(.fileSharing))
    }
}
