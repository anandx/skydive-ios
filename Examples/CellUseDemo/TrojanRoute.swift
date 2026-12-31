import Foundation
import Security
import Network

enum TrojanFailure: LocalizedError {
    case invalid, vault, listener, destination, connection, response
    var errorDescription: String? {
        switch self {
        case .invalid: "Check the Trojan host, port, password and optional TLS server name."
        case .vault: "Unlock this iPhone and check Automatic proxy in Settings."
        case .listener: "Couldn’t start the private proxy. Check Automatic proxy in Settings."
        case .destination: "This destination is not allowed by the automatic proxy."
        case .connection: "Proxy connection failed. Check the node, password and TLS server name."
        case .response: "The service did not return an HTTPS response."
        }
    }
}

struct TrojanProfile: Codable, Sendable {
    var enabled = false
    var host = ""
    var port: UInt16 = 443
    var password = ""
    var sni = ""

    private static func validHost(_ value: String) -> Bool {
        if IPv4Address(value) != nil || IPv6Address(value) != nil { return true }
        guard !value.isEmpty, value.utf8.count <= 253 else { return false }
        return value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
            label.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || $0 == 45 }
        }
    }

    func validate() throws {
        guard Self.validHost(host), port != 0, !password.isEmpty, password.utf8.count <= 4096,
              sni.isEmpty || Self.validHost(sni) else { throw TrojanFailure.invalid }
    }
}

/// One device-only keychain item. Never fall back to direct on corrupt or locked data.
enum TrojanVault {
    // Keep only the opt-in outside Keychain. A disabled route never reads credentials.
    static let enabledKey = "skyphone.automaticProxy.enabled"

    static func activeProfile(defaults: UserDefaults = .standard,
                              readNode: () throws -> TrojanProfile? = TrojanVault.read) throws -> TrojanProfile? {
        guard defaults.bool(forKey: enabledKey) else { return nil }
        guard let profile = try readNode(), profile.enabled else { throw TrojanFailure.vault }
        return profile
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "SkyPhone") + ".trojan.v1",
         kSecAttrAccount as String: "node"]
    }

    static func read() throws -> TrojanProfile? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let profile = try? JSONDecoder().decode(TrojanProfile.self, from: data)
        else { throw TrojanFailure.vault }
        try profile.validate()
        return profile
    }

    static func save(_ profile: TrojanProfile) throws {
        try profile.validate()
        let fields: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(profile),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw TrojanFailure.vault }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw TrojanFailure.vault }
    }
}

private final class NoProxyRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
enum TrojanRoute {
    static func permits(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", (url.port ?? 443) == 443,
              url.user == nil, url.password == nil, let host = url.host?.lowercased() else { return false }
        return host == "chatgpt.com" || host == "auth.openai.com"
    }

    /// Every call owns its listener, port, secret and connection pool. A VPN
    /// switch cannot reuse an old direct connection in a proxied request.
    static func data(_ request: URLRequest, via profile: TrojanProfile) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        try profile.validate()
        guard permits(request.url) else { throw TrojanFailure.destination }
        let relay: TrojanRelay
        do { relay = try TrojanRelay(profile) } catch { throw TrojanFailure.listener }
        defer { relay.stop() }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = min(45, request.timeoutInterval)
        config.proxyConfigurations = [try await relay.start()]
        try Task.checkCancellation()
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let result = try await session.data(for: request, delegate: NoProxyRedirect())
            try Task.checkCancellation()
            return result
        } catch {
            try Task.checkCancellation()
            if (error as? URLError)?.code == .timedOut { throw URLError(.timedOut) }
            throw TrojanFailure.connection
        }
    }

    static func test(_ profile: TrojanProfile, host: String) async throws -> Int {
        guard let url = URL(string: "https://" + host + "/"), permits(url) else { throw TrojanFailure.destination }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "HEAD"
        let (_, response) = try await data(request, via: profile)
        guard let http = response as? HTTPURLResponse else { throw TrojanFailure.response }
        return http.statusCode
    }
}
