/// Only allow predefined milestones and reasons into analytics and feedback.
/// No pairing codes, device names, transport messages or pairing records.
public struct PairingAttempt: Sendable {
    public enum Phase: String, Sendable {
        case starting, codeShown, peerConnected, saving, saved, ready
    }
    public enum Failure: String, Sendable {
        case timedOut, backgroundExpired, incorrectCode, rejected, authentication
        case connectionLost, secureConnectionFailed, corruptRecord
        case localNetworkDenied, transport, cancelled, developerModeRetry, connectionFailed, developerImage
    }

    public private(set) var phase: Phase = .starting
    public private(set) var failure: Failure?
    private let started: ContinuousClock.Instant
    private var phaseStart: ContinuousClock.Instant

    public init(now: ContinuousClock.Instant = .now) {
        started = now
        phaseStart = now
    }

    public var canRetryDeveloperMode: Bool {
        failure == nil && (phase == .codeShown || phase == .peerConnected)
    }

    public var canRefreshCode: Bool {
        (failure == .backgroundExpired || failure == .timedOut) && (phase == .codeShown || phase == .peerConnected)
    }

    public func elapsed(at now: ContinuousClock.Instant = .now) -> Int {
        Int(started.duration(to: now).components.seconds)
    }

    public func expired(at now: ContinuousClock.Instant = .now) -> Bool {
        guard failure == nil else { return false }
        let duration = phaseStart.duration(to: now)
        switch phase {
        case .starting: return duration >= .seconds(20)
        case .codeShown, .peerConnected: return duration >= .seconds(120)
        // DeviceHub owns the persistence deadline. Never tear down a write
        // because the UI hid the code or the user spent time in Settings.
        case .saving, .saved, .ready: return false
        }
    }

    public mutating func advance(to next: Phase, now: ContinuousClock.Instant = .now) -> Bool {
        guard failure == nil else { return false }
        switch (phase, next) {
        case (.starting, .codeShown), (.codeShown, .peerConnected),
             (.codeShown, .saving), (.peerConnected, .saving),
             (.saving, .saved), (.saved, .ready):
            phase = next
            phaseStart = now
            return true
        default: return false
        }
    }

    public mutating func fail(_ reason: Failure) -> Bool {
        guard failure == nil, phase != .ready else { return false }
        failure = reason
        return true
    }
}
