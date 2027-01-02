import Foundation
import Security

// MARK: - Anubis Router Usage

/// Anubis Router is prepaid: `GET /me/credits` reports what the account behind the key has
/// left, next to what was added to it and what its calls have used, all in one currency.
protocol AnubisRouterAPIKeyProviding {
    func apiKey() -> String?
}

enum AnubisRouterKeychain {
    private static let service = "com.Ebullioscopic.Atoll.anubisrouter"
    private static let account = "api-key"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func read() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Checks for a saved key without loading the secret.
    static func hasKey() -> Bool {
        var query = baseQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func save(_ apiKey: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(apiKey.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        guard updateStatus == errSecSuccess || updateStatus == errSecItemNotFound else {
            throw AnubisRouterKeychainError(status: updateStatus)
        }
        if updateStatus == errSecItemNotFound {
            let item = baseQuery.merging(attributes) { _, new in new }
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw AnubisRouterKeychainError(status: addStatus) }
        }
    }

    static func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AnubisRouterKeychainError(status: status)
        }
    }
}

struct AnubisRouterKeychainError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? { String(localized: "Unable to store the Anubis Router key (Keychain status \(status)).") }
}

struct AnubisRouterAPIKeyStore: AnubisRouterAPIKeyProviding {
    func apiKey() -> String? { AnubisRouterKeychain.read() }
}

struct AnubisRouterWallet: Equatable, Decodable {
    let currency: String
    /// Can end slightly below zero: a call's cost is only known once it finishes.
    let balance: Double
    /// Everything added to the account so far.
    let credits: Double
    /// Everything its calls have used.
    let consumed: Double

    enum CodingKeys: String, CodingKey {
        case currency, balance, credits, consumed
    }

    init(currency: String, balance: Double, credits: Double, consumed: Double) {
        self.currency = currency
        self.balance = balance
        self.credits = credits
        self.consumed = consumed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        currency = try container.decode(String.self, forKey: .currency)
        balance = try Self.decodeAmount(.balance, from: container)
        credits = try Self.decodeAmount(.credits, from: container)
        consumed = try Self.decodeAmount(.consumed, from: container)
    }

    /// Amounts arrive as decimal strings ("12.34"); numbers are accepted too. Anything else
    /// throws, so a changed response never reads as an empty balance.
    private static func decodeAmount(_ key: CodingKeys, from container: KeyedDecodingContainer<CodingKeys>) throws -> Double {
        if let value = try? container.decode(String.self, forKey: key), let amount = Double(value) { return amount }
        return try container.decode(Double.self, forKey: key)
    }
}

struct AnubisRouterCreditsResponse: Decodable, Equatable {
    /// Null for an account that never had a prepaid balance.
    let wallet: AnubisRouterWallet?
}

struct AnubisRouterClient {
    typealias RequestHandler = (URLRequest) async throws -> (Data, URLResponse)

    private let requestHandler: RequestHandler
    private let creditsURL = URL(string: "https://api.anubisrouter.com/me/credits")!

    init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.requestHandler = { request in try await session.data(for: request) }
    }

    init(requestHandler: @escaping RequestHandler) {
        self.requestHandler = requestHandler
    }

    func fetchSnapshot(apiKey: String, now: Date) async throws -> UsageSnapshot {
        let response = try await fetchCredits(apiKey: apiKey)
        var snapshot = UsageSnapshot()
        snapshot.anubisRouterWallet = response.wallet
        snapshot.lastUpdated = now
        return snapshot
    }

    func fetchCredits(apiKey: String) async throws -> AnubisRouterCreditsResponse {
        var request = URLRequest(url: creditsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await requestHandler(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AnubisRouterClientError.httpFailure
        }
        do { return try JSONDecoder().decode(AnubisRouterCreditsResponse.self, from: data) }
        catch { throw AnubisRouterClientError.invalidResponse }
    }
}

enum AnubisRouterClientError: LocalizedError {
    case httpFailure
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .httpFailure: return String(localized: "Anubis Router request failed. Check the saved API key.")
        case .invalidResponse: return String(localized: "Anubis Router returned an invalid response")
        }
    }
}

struct AnubisRouterUsageProvider: UsageProvider {
    let id: ProviderID = .anubisRouter
    let keySource: AnubisRouterAPIKeyProviding
    let client: AnubisRouterClient

    init(keySource: AnubisRouterAPIKeyProviding = AnubisRouterAPIKeyStore(), client: AnubisRouterClient = AnubisRouterClient()) {
        self.keySource = keySource
        self.client = client
    }

    func fetchSnapshot(now: Date) async throws -> UsageSnapshot {
        guard let apiKey = keySource.apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            throw UsageError.notConfigured(String(localized: "Anubis Router API key not configured"))
        }
        return try await client.fetchSnapshot(apiKey: apiKey, now: now)
    }
}
