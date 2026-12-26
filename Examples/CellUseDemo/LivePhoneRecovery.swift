import Foundation

// One budget for the entire live call. A flapping phone must not renew it
// just by publishing a single frame. The realtime peer is never replaced.
struct LivePhoneRecovery {
    enum PickerReturn { case wait, proceed, lost }
    static func pickerReturn(sameSession: Bool, ready: Bool, elapsed: Double) -> PickerReturn {
        guard sameSession else { return .lost }
        if ready { return .proceed }
        return elapsed < 2 ? .wait : .lost
    }

    enum Step: Equatable { case wait, connect, adopt, end }
    private(set) var attempts = 0
    private(set) var began: Double?
    private var lostRouteAt: Double?
    private var nextAttempt = 0.0
    private var awaitingAction: Double?

    mutating func begin(now: Double) {
        lostRouteAt = nil
        began = now
        nextAttempt = now
        awaitingAction = nil
    }

    mutating func step(now: Double, authorized: Bool, busy: Bool, retryable: Bool,
                       connected: Bool, reachable: Bool, routeDisconnected: Bool = false) -> Step {
        guard let began, authorized, now - began < 15 else { return .end }
        // Local retries cannot revive a disconnected provider. Allow a
        // transient path change to settle without switching VPNs in-call.
        if routeDisconnected && !connected {
            if lostRouteAt == nil { lostRouteAt = now }
            if let lostRouteAt, now - lostRouteAt >= 2 { return .end }
            return .wait
        }
        lostRouteAt = nil
        if busy { return .wait }
        if connected { return attempts > 0 ? .adopt : .end }
        guard retryable, attempts < 2 else { return .end }
        guard reachable, now >= nextAttempt else { return .wait }
        attempts += 1
        nextAttempt = now + 1
        return .connect
    }

    mutating func published(at now: Double) -> Double? {
        guard let began else { return nil }
        self.began = nil
        awaitingAction = now
        return now - began
    }

    mutating func accepted(arrival: Double, now: Double) -> Double? {
        guard let frame = awaitingAction, arrival >= frame else { return nil }
        awaitingAction = nil
        return now - frame
    }
}
