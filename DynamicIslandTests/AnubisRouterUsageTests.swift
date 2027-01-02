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

import XCTest

@testable import Atoll

/// Anubis Router reports a prepaid balance, like DeepSeek, in a single currency.
final class AnubisRouterUsageTests: XCTestCase {
    private func response(_ body: String, status: Int = 200) -> AnubisRouterClient {
        AnubisRouterClient { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.anubisrouter.com/me/credits")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
            return (
                Data(body.utf8),
                HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            )
        }
    }

    func testDecodesStringAmounts() async throws {
        let client = response(#"{"wallet":{"currency":"USD","balance":"25.50","credits":"50.00","consumed":"24.50","reserved":"0","requests":312}}"#)

        let snapshot = try await client.fetchSnapshot(apiKey: "test-key", now: Date())

        XCTAssertEqual(snapshot.anubisRouterWallet, AnubisRouterWallet(currency: "USD", balance: 25.5, credits: 50, consumed: 24.5))
    }

    func testReadsNumbersAndKeepsABalanceBelowZero() async throws {
        let client = response(#"{"wallet":{"currency":"USD","balance":-0.03,"credits":5,"consumed":5.03}}"#)
        let credits = try await client.fetchCredits(apiKey: "test-key")
        XCTAssertEqual(credits.wallet?.balance, -0.03)
    }

    func testAccountWithoutAWalletHasNoBalance() async throws {
        let client = response(#"{"wallet":null}"#)
        let snapshot = try await client.fetchSnapshot(apiKey: "test-key", now: Date())
        XCTAssertNil(snapshot.anubisRouterWallet)
    }

    func testUnreadableBalanceIsAnErrorNotZero() async {
        let client = response(#"{"wallet":{"currency":"USD","credits":"50.00","consumed":"24.50"}}"#)
        do {
            _ = try await client.fetchCredits(apiKey: "test-key")
            XCTFail("Expected a wallet without a balance to throw")
        } catch {
            XCTAssertEqual(error as? AnubisRouterClientError, .invalidResponse)
        }
    }

    func testRejectedKeyIsAnError() async {
        let client = response(#"{"error":{"message":"Invalid key","type":"authentication_error"}}"#, status: 401)
        do {
            _ = try await client.fetchCredits(apiKey: "test-key")
            XCTFail("Expected a 401 to throw")
        } catch {
            XCTAssertEqual(error as? AnubisRouterClientError, .httpFailure)
        }
    }

    func testProviderRequiresConfiguredKey() async {
        let provider = AnubisRouterUsageProvider(keySource: TestAnubisRouterKeySource(key: "  "), client: AnubisRouterClient { _ in
            XCTFail("Missing Anubis Router key must not create a request")
            throw AnubisRouterClientError.httpFailure
        })
        do {
            _ = try await provider.fetchSnapshot(now: Date())
            XCTFail("Expected missing key to throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Anubis Router API key not configured")
        }
    }
}

private struct TestAnubisRouterKeySource: AnubisRouterAPIKeyProviding {
    let key: String?
    func apiKey() -> String? { key }
}
