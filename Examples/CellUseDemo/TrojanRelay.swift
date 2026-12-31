import Foundation
import Network
import Security
import CommonCrypto

/// A private HTTP CONNECT endpoint for exactly one URLSession request. Its only
/// outbound protocol is standard Trojan TCP over verified TLS. Never decrypt
/// the inner TLS connection between URLSession and the service.
@MainActor
final class TrojanRelay {
    private let listener: NWListener
    private let profile: TrojanProfile
    private let secret = UUID().uuidString
    private let ready = AsyncThrowingStream<UInt16, Error>.makeStream()
    private var clients: [UUID: TrojanFlow] = [:]
    private var stopped = false

    init(_ profile: TrojanProfile) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        self.profile = profile
    }

    func start() async throws -> ProxyConfiguration {
        let deadline = Task { [weak self] in
            try await Task.sleep(for: .seconds(3))
            self?.ready.continuation.finish(throwing: TrojanFailure.listener)
        }
        defer { deadline.cancel() }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready:
                    if let port = self.listener.port {
                        self.ready.continuation.yield(port.rawValue)
                        self.ready.continuation.finish()
                    } else { self.stop() }
                case .failed, .cancelled: self.stop()
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] client in
            Task { @MainActor in
                guard let self, !self.stopped, self.clients.count < 6 else {
                    client.cancel()
                    return
                }
                let id = UUID()
                let flow = TrojanFlow(client, profile: self.profile, secret: self.secret) { [weak self] in
                    self?.clients[id] = nil
                }
                self.clients[id] = flow
                flow.start()
            }
        }
        listener.start(queue: .main)
        for try await number in ready.stream {
            try Task.checkCancellation()
            guard !stopped, let port = NWEndpoint.Port(rawValue: number) else { break }
            var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port),
                                           tlsOptions: nil)
            proxy.applyCredential(username: "sky", password: secret)
            proxy.allowFailover = false
            // All requests of this disposable session go to the loopback relay.
            // A fixed destination allowlist is enforced twice, before and inside it.
            return proxy
        }
        try Task.checkCancellation()
        throw TrojanFailure.listener
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        ready.continuation.finish(throwing: TrojanFailure.listener)
        listener.cancel()
        for flow in clients.values { flow.stop() }
        clients.removeAll()
    }
}

/// NWConnection callbacks and all mutable state are confined to queue.
/// One outstanding receive per direction, rescheduled only after the write.
final class TrojanFlow: @unchecked Sendable {
    private let queue = DispatchQueue(label: "SkyPhone.Trojan.flow")
    private let client: NWConnection
    private let profile: TrojanProfile
    private let basic: String
    private let finished: @MainActor @Sendable () -> Void
    private var server: NWConnection?
    private var closed = false
    private var opened = false
    private var input = Data()

    init(_ client: NWConnection, profile: TrojanProfile, secret: String,
         finished: @escaping @MainActor @Sendable () -> Void) {
        self.client = client
        self.profile = profile
        basic = Data(("sky:" + secret).utf8).base64EncodedString()
        self.finished = finished
    }

    func start() {
        queue.async { [self] in
            guard !closed else { return }
            client.start(queue: queue)
            readConnect()
            queue.asyncAfter(deadline: .now() + 10) { [weak self] in
                if self?.opened == false { self?.close() }
            }
        }
    }

    func stop() { queue.async { [self] in close() } }

    private func close() {
        guard !closed else { return }
        closed = true
        client.cancel()
        server?.cancel()
        Task { @MainActor [finished] in finished() }
    }

    private func readConnect() {
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192 - input.count) { [weak self] data, _, eof, error in
            guard let self, !self.closed else { return }
            guard error == nil, !eof, let data, !data.isEmpty else { self.close(); return }
            self.input.append(data)
            let target = self.input.withUnsafeBytes { bytes in
                sky_connect_target(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, self.basic)
            }
            if target == SKY_MORE && self.input.count < 8192 { self.readConnect(); return }
            self.input.removeAll()
            if target == SKY_CHALLENGE {
                let challenge = "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"SkyPhone\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                self.client.send(content: Data(challenge.utf8), completion: .contentProcessed { [weak self] _ in
                    self?.close()
                })
            } else if target == SKY_CHAT || target == SKY_AUTH {
                self.dial(target)
            } else { self.close() }
        }
    }

    static func header(password: String, target: Int32) -> Data? {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA224_DIGEST_LENGTH))
        let passwordData = Data(password.utf8)
        passwordData.withUnsafeBytes { bytes in
            _ = CC_SHA224(bytes.baseAddress, CC_LONG(bytes.count), &digest)
        }
        var header = [UInt8](repeating: 0, count: 96)
        let count = sky_trojan_header(target, digest, digest.count, &header, 96)
        return count > 0 ? Data(header.prefix(count)) : nil
    }

    private func dial(_ target: Int32) {
        guard let port = NWEndpoint.Port(rawValue: profile.port),
              let prefix = Self.header(password: profile.password, target: target) else { close(); return }
        let tls = NWProtocolTLS.Options()
        if !profile.sni.isEmpty {
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, profile.sni)
        }
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let upstream = NWConnection(host: NWEndpoint.Host(profile.host), port: port, using: parameters)
        server = upstream
        upstream.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed, let upstream = self.server else { return }
            switch state {
            case .ready:
                guard !self.opened else { return }
                self.opened = true
                let ok = Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8)
                self.client.send(content: ok, completion: .contentProcessed { [weak self] error in
                    guard let self, !self.closed else { return }
                    guard error == nil else { self.close(); return }
                    self.pump(from: self.client, to: upstream, prefix: prefix)
                    self.pump(from: upstream, to: self.client)
                })
            case .failed, .cancelled: self.close()
            default: break
            }
        }
        upstream.start(queue: queue)
    }

    private func pump(from source: NWConnection, to destination: NWConnection, prefix: Data? = nil) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] bytes, _, eof, error in
            guard let self, !self.closed else { return }
            guard let bytes, !bytes.isEmpty else { self.close(); return }
            let packet = prefix.map { $0 + bytes } ?? bytes
            let last = eof || error != nil
            destination.send(content: packet, completion: .contentProcessed { [weak self] failure in
                guard let self, !self.closed else { return }
                if last || failure != nil { self.close() }
                else { self.pump(from: source, to: destination) }
            })
        }
    }
}
