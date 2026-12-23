import Foundation
import Network

// This server cannot complete the outer TLS handshake. It only checks that
// URLSession's authenticated CONNECT arrived and the relay dialed over TLS.
@MainActor
private final class TLSProbe {
    private let listener: NWListener
    private let ports = AsyncThrowingStream<UInt16, Error>.makeStream()
    private var peer: NWConnection?
    private(set) var sawTLS = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        let timeout = Task { [weak self] in
            try await Task.sleep(for: .seconds(4))
            self?.ports.continuation.finish(throwing: TrojanFailure.listener)
        }
        defer { timeout.cancel() }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                if case .ready = state, let port = self.listener.port {
                    self.ports.continuation.yield(port.rawValue)
                    self.ports.continuation.finish()
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                self.peer = connection
                connection.start(queue: .main)
                connection.receive(minimumIncompleteLength: 3, maximumLength: 4096) { [weak self] bytes, _, _, _ in
                    Task { @MainActor in
                        if let bytes, bytes.starts(with: [0x16, 0x03]) { self?.sawTLS = true }
                        connection.cancel()
                    }
                }
            }
        }
        listener.start(queue: .main)
        for try await port in ports.stream { return port }
        throw TrojanFailure.listener
    }

    func stop() { peer?.cancel(); listener.cancel() }
}

@main
struct ProxySmoke {
    @MainActor static func main() async throws {
        for url in ["https://chatgpt.com/realtime/sd", "https://auth.openai.com/oauth/token"] {
            precondition(TrojanRoute.permits(URL(string: url)))
        }
        for url in ["http://chatgpt.com", "https://chatgpt.com.evil.test", "https://10.7.0.1",
                    "https://chatgpt.com:444", "https://login@auth.openai.com", "https://api.openai.com"] {
            precondition(!TrojanRoute.permits(URL(string: url)))
        }
        var profile = TrojanProfile(enabled: true, host: "127.0.0.1", port: 443, password: "abc", sni: "example.test")
        try profile.validate()
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        func checkOff() throws {
            let result = try TrojanVault.activeProfile(defaults: prefs) { fatalError("Unexpected Keychain read") }
            precondition(result == nil)
        }
        try checkOff()
        prefs.set(true, forKey: TrojanVault.enabledKey)
        let active = try TrojanVault.activeProfile(defaults: prefs) { profile }
        precondition(active?.host == profile.host)
        for node in [nil, TrojanProfile()] {
            do { _ = try TrojanVault.activeProfile(defaults: prefs) { node }; fatalError("Invalid opt-in") }
            catch TrojanFailure.vault {}
        }
        do { _ = try TrojanVault.activeProfile(defaults: prefs) { throw TrojanFailure.vault }; fatalError("Lost error") }
        catch TrojanFailure.vault {}
        prefs.set(false, forKey: TrojanVault.enabledKey)
        try checkOff()
        for invalid in ["", "a..b", "abc/test", "user@host", "a:443", "-bad", "https://fake.test"] {
            var bad = profile
            bad.host = invalid
            do { try bad.validate(); fatalError("Invalid server accepted") }
            catch TrojanFailure.invalid {}
        }
        let expected = "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7\r\n"
        let frame = TrojanFlow.header(password: "abc", target: Int32(SKY_CHAT))
        precondition(frame == Data(expected.utf8) + Data([1, 3, 11]) + Data("chatgpt.com".utf8) + Data([1, 187, 13, 10]))
        let probe = try TLSProbe()
        defer { probe.stop() }
        profile.port = try await probe.start()
        do {
            _ = try await TrojanRoute.test(profile, host: "chatgpt.com")
            fatalError("Invalid TLS server should never produce a successful response")
        } catch TrojanFailure.connection {}
        precondition(probe.sawTLS, "Check loopback CONNECT authentication and NWListener binding")
        print("Trojan smoke: allowlist, profile, digest, authenticated CONNECT and TLS failure passed.")
    }
}
