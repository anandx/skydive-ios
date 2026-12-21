import Foundation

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
    var forbiddenBody: ForbiddenBody?
    var denialWrite: DenialWrite = .notAttempted
    var availabilityAtRequest: SkydiveAvailability?
    var refreshed = false

    var forbiddenProperties: [String:String] {
        guard stage == .sessionAnswer, httpStatus == 403, let forbiddenBody else { return [:] }
        return ["session_403_body":forbiddenBody.rawValue,
                "session_403_availability":availabilityAtRequest?.rawValue ?? "notChecked",
                "session_403_denial_write":denialWrite.rawValue,
                "session_403_auth":refreshed ? "refreshed" : "original"]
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
    enum Result { case reachable, unreachable, unknown }

    static func isNetworkFailure(_ error: Error) -> Bool {
        guard let url = error as? URLError else { return false }
        return [.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                .networkConnectionLost, .notConnectedToInternet].contains(url.code)
    }

    // A response (including 401/403) demonstrates connectivity. Never send credentials.
    static func check() async -> Result {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 4
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:URL(string:"https://chatgpt.com/")!)
        request.httpMethod = "HEAD"
        do {
            let (_, response) = try await session.data(for:request)
            return response is HTTPURLResponse ? .reachable : .unknown
        } catch {
            return isNetworkFailure(error) ? .unreachable : .unknown
        }
    }

    static func possibleConflict(before: Result, after: Result) -> Bool {
        before == .reachable && after == .unreachable
    }
}
