#!/bin/bash
# Exercise the setup actions with an in-memory listener and no device or vault.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/Return.swift" <<'SWIFT'
import Foundation

@MainActor final class Setup {
    enum Stage { case pairing, preparingPairing, pair, finding }
    enum Phase { case active, background }
    var refreshOnStart = false
    var stage = Stage.pairing, phase = Phase.active
    var pairing = true, advertising = true, pairedNow = false
    var needsPairingRetry = false, retriedDiscovery = false, helpExpanded = false
    var pairingAttempt: PairingAttempt? = PairingAttempt()
    var work: Task<Void,Never>?
    var model: Setup { self }
    var starts = 1, stops = 0, reveals = 0
    var handoff = SetupJourney.Handoff()
    let journey = SetupJourney { _,_,_,_ in }
    init() { _ = pairingAttempt?.advance(to:.awaitingApproval) }
    func pairingFailed(_ reason: PairingAttempt.Failure, cancellationSource: PairingAttempt.CancellationSource = .cleanup) {
        _ = pairingAttempt?.fail(reason, cancellationSource:cancellationSource)
    }
    func cancelPairing() async { stops += 1; pairing = false }
    func retryWaitingPairing() { precondition(!pairing); starts += 1 }
    func reveal() { reveals += 1 }
    func roundTrip() { recordHandoff(.background); recordHandoff(.active) }
    func restart() { restartWaitingPairing() }
    func missing() { retryDiscovery(.pairingModeMissing) }
    enum Check { case discovery, firstFrame }
    var phoneCheck = Check.discovery
    var cellularTarget: Int?, missingImage: Int?
    var retryPair = false, restoreData = false
    enum Status { case connected, disconnected, connecting, invalid }
    var checkedOwnVPN = false, usingExistingRoute = false
    var localConnection: Setup { self }
    var status = Status.connected
    var showsLostVPN: Bool { lostDiscoveryVPN }
    var showsDiscoveryHint: Bool { discoveryMiss }
    typealias ScenePhase = Phase
SWIFT
sed -n -e '/^    private var waitingForPeer:/,/^    }$/p' \
       -e '/^    private var lostDiscoveryVPN:/,/^    }$/p' \
       -e '/^    private var discoveryMiss:/,/^    }$/p' \
       -e '/^    private func recordHandoff(/,/^    }$/p' \
       -e '/^    private func restartWaitingPairing(/,/^    }$/p' \
       -e '/^    private func retryDiscovery(/,/^    }$/p' \
       "${1:-Examples/CellUseDemo/PhoneSetup.swift}" >> "$tmp/Return.swift"
cat >> "$tmp/Return.swift" <<'SWIFT'
}
@main struct Tests {
    @MainActor static func main() async {
        let recovery = Setup()
        for reason in [SetupJourney.Reason.savedPairingNotFound, .newPairingNotFound, .discoveryStalled] {
            recovery.journey.record(.blocked(reason))
            precondition(recovery.showsDiscoveryHint)
        }
        for status in [Setup.Status.connected, .connecting, .disconnected, .invalid] {
            recovery.status = status
            for owned in [true, false] {
                recovery.checkedOwnVPN = owned
                for shared in [true, false] {
                    recovery.usingExistingRoute = shared
                    precondition(recovery.showsLostVPN == (owned && !shared && status == .disconnected))
                }
            }
        }
        recovery.phoneCheck = .firstFrame
        precondition(!recovery.showsDiscoveryHint)
        recovery.phoneCheck = .discovery
        recovery.restoreData = true
        precondition(!recovery.showsDiscoveryHint)
        recovery.restoreData = false
        recovery.cellularTarget = 1
        precondition(!recovery.showsDiscoveryHint)
        recovery.cellularTarget = nil
        recovery.missingImage = 1
        precondition(!recovery.showsDiscoveryHint)
        recovery.missingImage = nil
        recovery.retryPair = true
        precondition(!recovery.showsDiscoveryHint)
        recovery.retryPair = false
        for reason in [SetupJourney.Reason.authenticationFailed, .localNetworkDenied, .secureConnectionFailed] {
            recovery.journey.record(.blocked(reason))
            precondition(!recovery.showsDiscoveryHint)
        }
        let delayed = Setup()
        delayed.roundTrip()
        delayed.roundTrip()
        precondition(delayed.starts == 1 && delayed.stops == 0)
        for phase in [PairingAttempt.Phase.peerConnected, .saving, .saved] {
            precondition(delayed.pairingAttempt?.advance(to:phase) == true)
            if phase == .saved { delayed.pairedNow = true; delayed.stage = .finding }
            delayed.restart()
            delayed.missing()
            guard delayed.reveals == 0 else { print("stale menu reopened discovery after approval"); exit(1) }
            precondition(delayed.work == nil && delayed.pairingAttempt?.failure == nil)
        }
        let retry = Setup()
        retry.roundTrip()
        retry.restart()
        retry.restart()
        await retry.work?.value
        precondition(retry.starts == 2 && retry.stops == 1 && retry.pairingAttempt?.cancellationSource == .restart)
        let missing = Setup()
        missing.missing()
        precondition(missing.reveals == 1 && missing.pairingAttempt?.failure == .developerModeRetry)
        print("Return, delayed approval, stale help actions and single restart passed")
    }
}
SWIFT
swiftc -swift-version 6 "$tmp/Return.swift" Examples/CellUseDemo/SetupJourney.swift \
    Runtime/Sources/PhoneProbeCore/PairingAttempt.swift -o "$tmp/test"
"$tmp/test"
