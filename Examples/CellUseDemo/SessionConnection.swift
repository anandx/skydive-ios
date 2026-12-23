import Foundation

extension URLSession {
    // Read the saved choice per request, including token renewal and the VPN probe.
    // The original session (including URLProtocol fixtures) handles system mode.
    func skyData(for request: URLRequest, delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (Data, URLResponse) {
        #if os(iOS)
        if let profile = try TrojanVault.read(), profile.enabled {
            return try await TrojanRoute.data(request, via: profile)
        }
        #endif
        return try await data(for: request, delegate: delegate)
    }
}

/// Only finite categories and numeric transport metadata may reach analytics.
@MainActor
final class SessionConnection {
    enum Stage: String {
        case microphonePermission, audioSession, peerCreation, mediaTracks, dataChannel
        case offer, localDescription, iceGathering, authentication, realtimeRequest
        case sessionAnswer, remoteDescription, channelOpen, audioStream, videoStream
    }
    var stage: Stage = .microphonePermission
    var httpStatus: Int?
    enum ForbiddenBody: String {
        case jsonErrorObject, jsonDetailString, otherJSON, html, unknown

        // Describe the response format only. No signature proves entitlement denial yet.
        init(parsed: Any?, data: Data) {
            let object = parsed as? [String:Any]
            if object?["error"] is [String:Any] { self = .jsonErrorObject }
            else if object?["detail"] is String { self = .jsonDetailString }
            else if parsed != nil { self = .otherJSON }
            else {
                let prefix = String(decoding:data.prefix(256),as:UTF8.self)
                    .trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
                self = prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html") ? .html : .unknown
            }
        }
    }
    enum DenialWrite: String { case notAttempted, saved, failed }
    // Never copy server text, identifiers or arbitrary codes into analytics.
    enum ForbiddenCode: String {
        case missing, other, access_denied, permission_denied, insufficient_permissions
        case invalid_token, token_expired, unsupported_country_region_territory, rate_limit_exceeded
        init(parsed: Any?) {
            let error = (parsed as? [String:Any])?["error"] as? [String:Any]
            guard let code = error?["code"] as? String else { self = .missing; return }
            self = Self(rawValue:code) ?? .other
        }
    }
    var forbiddenCode: ForbiddenCode = .missing
    var forbiddenBody: ForbiddenBody?
    var denialWrite: DenialWrite = .notAttempted
    var availabilityAtRequest: SkydiveAvailability?
    var refreshed = false

    var forbiddenProperties: [String:String] {
        guard stage == .sessionAnswer, httpStatus == 403, let forbiddenBody else { return [:] }
        return ["session_403_body":forbiddenBody.rawValue,
                "session_403_code":forbiddenCode.rawValue,
                "session_403_availability":availabilityAtRequest?.rawValue ?? "notChecked",
                "session_403_denial_write":denialWrite.rawValue,
                "session_403_auth":refreshed ? "refreshed" : "original"]
    }

    // A session POST may have succeeded even if its response timed out.
    // Allow a slow answer without replaying the offer or starting a second session.
    static let answerTimeout: TimeInterval = 40
    private(set) var requestSeconds: TimeInterval?
    private(set) var requestCount = 0

    func requestAnswer(_ request: URLRequest, via http: URLSession) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        stage = .realtimeRequest
        httpStatus = nil
        requestCount += 1
        let start = ProcessInfo.processInfo.systemUptime
        defer { requestSeconds = ProcessInfo.processInfo.systemUptime - start }
        return try await http.skyData(for:request)
    }

    var answerTimedOut: Bool {
        stage == .realtimeRequest && networkCode == URLError.timedOut.rawValue
    }

    var networkCode: Int?
    var audioCode: Int?

    func record(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { networkCode = ns.code }
        if stage == .audioSession && ns.domain == NSOSStatusErrorDomain { audioCode = ns.code }
    }
}

enum ChatGPTReachability {
    enum Result: String, Sendable { case reachable, unreachable, unknown }

    static func isNetworkFailure(_ error: Error) -> Bool {
        #if os(iOS)
        // A local proxy error cannot establish that the VPN broke connectivity.
        if error is TrojanFailure { return false }
        #endif
        guard let url = error as? URLError else { return false }
        return [.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                .networkConnectionLost, .notConnectedToInternet].contains(url.code)
    }

    // A response (including 401/403) demonstrates connectivity. Never send credentials.
    static func check() async -> Result {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 4
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:URL(string:"https://chatgpt.com/")!, timeoutInterval:4)
        request.httpMethod = "HEAD"
        do {
            let (_, response) = try await session.skyData(for:request)
            return response is HTTPURLResponse ? .reachable : .unknown
        } catch {
            return isNetworkFailure(error) ? .unreachable : .unknown
        }
    }

    // A route handoff can briefly drop packets. Only warn on two transport
    // failures, never on an HTTP status, cancelled task or indeterminate probe.
    static func afterSwitch(probe: @Sendable () async -> Result = { await check() }) async -> Result {
        guard !Task.isCancelled else { return .unknown }
        let first = await probe()
        guard first == .unreachable else { return first }
        do { try await Task.sleep(for: .milliseconds(600)) }
        catch { return .unknown }
        return await probe()
    }

    static func possibleConflict(before: Result, after: Result) -> Bool {
        before == .reachable && after == .unreachable
    }
}
