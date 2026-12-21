import Foundation

/// Only finite stage names and numeric transport metadata may reach analytics.
@MainActor
final class SessionConnection {
    enum Stage: String {
        case microphonePermission, audioSession, peerCreation, mediaTracks, dataChannel
        case offer, localDescription, iceGathering, authentication, realtimeRequest
        case sessionAnswer, remoteDescription, channelOpen, audioStream, videoStream
    }
    var stage: Stage = .microphonePermission
    var httpStatus: Int?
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
