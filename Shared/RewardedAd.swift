import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum RewardError: LocalizedError {
    case setup, connection, configuration
    var errorDescription: String? {
        switch self {
        case .setup: return "Pair Rewarded Ads in Atlas → Network first."
        case .connection: return "Can’t confirm the timer. Check Tailscale and refresh in Atlas."
        case .configuration: return "Check the Pi helper code, phone, exact domains and Pi-hole blocking."
        }
    }
}

private final class RewardRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct RewardAccess: Codable {
    struct Status: Decodable {
        let remaining: Int
        let domains: [String]
        let phone: String
    }
    enum Action: String { case status = "GET", start = "POST", stop = "DELETE" }
    let host: String
    let token: String

    func request(_ action: Action) throws -> URLRequest {
        guard host.wholeMatch(of: #/[a-z0-9-]+\.[a-z0-9-]+\.ts\.net/#) != nil,
              token.wholeMatch(of: #/[a-f0-9]{64}/#) != nil,
              let url = URL(string: "https://\(host):8443/v1/reward") else { throw RewardError.configuration }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = action.rawValue
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    func send(_ action: Action) async throws -> Status {
        let request = try request(action)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config, delegate: RewardRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { throw RewardError.connection }
        if http.statusCode == 403 || http.statusCode == 503 { throw RewardError.configuration }
        guard http.statusCode == 200, let status = try? JSONDecoder().decode(Status.self, from: data),
              (0...120).contains(status.remaining), !status.domains.isEmpty,
              action != .start || status.remaining > 0,
              action != .stop || status.remaining == 0 else { throw RewardError.connection }
        return status
    }
}

#if canImport(AppIntents)
import AppIntents
import Security

extension RewardAccess {
    // Only the scoped helper credential is shared with the extension.
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrAccessGroup as String: "group.com.alfredx48.lightswitch",
        kSecAttrService as String: "Atlas.Rewards",
        kSecAttrAccount as String: "timer"
    ]

    static func saved() throws -> Self? {
        var query = Self.query
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let code = SecItemCopyMatching(query as CFDictionary, &result)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let data = result as? Data else { throw RewardError.setup }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func save() throws {
        var item = Self.query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = try JSONEncoder().encode(self)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw RewardError.setup }
    }

    static func forget() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw RewardError.setup }
    }
}

struct StartRewardedAd: AppIntent {
    static var title: LocalizedStringResource = "Allow Rewarded Ads for 2 Minutes"
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let access = try RewardAccess.saved() else { throw RewardError.setup }
        let status = try await access.send(.start)
        return .result(dialog: "Rewarded Ads has \(status.remaining) seconds left.")
    }
}
#endif
