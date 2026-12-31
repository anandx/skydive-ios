#!/bin/bash
# Run the setup and model retry paths with a controlled stream in place of Bonjour.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
demo=Examples/CellUseDemo
cat > "$tmp/Retry.swift" <<'SWIFT'
import Foundation
import Network

struct Device: Sendable { let id: Int }
struct PairingRequest {}
struct PairSetupFailure: Error { let needsSaveRecovery: Bool }
enum DeviceHubError: Error {
    case incorrectPairingCode, pairingTimedOut, pairingRejected, peerAuthenticationFailed
    case connectionLost, secureConnectionFailed, corruptPairingRecord, localNetworkDenied
}
enum LocalPairing { static func allow(_ enabled: Bool) { precondition(!enabled) } }
struct PairingBackgroundWork {
    func start(journey: SetupJourney?, granted: () -> Void, expired: () -> Void) {}
    func finish(success: Bool) {}
    func update(_ phase: PairingAttempt.Phase) {}
}
@MainActor final class Setup {
    enum Stage { case welcome, reveal, preparingPairing, pair, pairing, expired, starting, failed }
    enum Phase { case active, background }
    enum Status { case connected, disconnected }
    enum Discovery { case checking, denied, stopped }
    enum Recovery { case none, pairAgain, verification }
    enum Event: Sendable { case advertising, waitingForCodeEntry, saving, paired(Device) }
    enum Step { case pairing }
    var model: Setup { self }
    var client: Setup? { self }
    var evidence: Setup { self }
    var localConnection: Setup { self }
    enum Interruption { case none, background, cancel }
    var interruption = Interruption.none
    var refreshOnStart = false
    var refreshes = 0
    var generation = 0, calls = 0, permissions = 0, consentChecks = 0
    var status = Status.connected, phase = Phase.active, stage = Stage.pair
    var recovery = Recovery.none, discoveryStatus = Discovery.checking
    var pairing = false, advertising = false, pairedNow = false, needsPairingSaveRecovery = false
    var needsPairingRetry = false, retriedDiscovery = false, helpExpanded = false
    var completedModeStep = false, modeDisabled = false, initialized = true, simulatedVPN = false
    var work: Task<Void,Never>?, pairingTask: Task<Void,Never>?
    var pairingAttempt: PairingAttempt?, lastFailure: DeviceHubError?, justPairedDevice: Device?
    var devices = [Device(id: 42)]
    var message = "", pairingHostName = PairingHostLabel.base
    var nearbyHosts: NWBrowser?
    var handoff = SetupJourney.Handoff()
    let journey = SetupJourney { _,_,_,_ in }
    var canStart: Bool { !pairing }
    func pair(_ request: PairingRequest) -> AsyncStream<Event> {
        calls += 1
        return AsyncStream { stream in stream.yield(.advertising) }
    }
    func stage(_ step: Step, generation: Int) {}
    func newRun() { generation += 1 }
    func startDiscovery() {}
    func endBackgroundLease() {}
    func interruptPairing(_ failure: PairingAttempt.Failure) { pairingFailed(failure) }
    func recordPairing(detail: PairSetupFailure? = nil) {}
    func updatePairingPermission() { permissions += 1 }
    func pairingServiceName() async throws -> String { "test" }
    func restartPhoneDiscovery(hostName: String) async throws {
        precondition(!pairing)
        // Simulate leaving while the old browser drains, before replacement.
        switch interruption {
        case .background: phase = .background; return
        case .cancel:
            work?.cancel()
            stage = .welcome
            throw CancellationError()
        case .none: break
        }
        refreshes += 1
        pairingHostName = hostName
    }
    func find(_ device: Device, justPaired: Bool) async { preconditionFailure() }
    func fail(_ error: Error) { preconditionFailure() }
    func fail(_ message: String, pair: Bool = false) { preconditionFailure(message) }
    func explain(_ message: String, pair: Bool) { preconditionFailure(message) }
    func begin(forcePair: Bool = false, refreshed: Bool = false) {
        precondition(forcePair && refreshed)
        consentChecks += 1
        stage = .starting
    }
    func reveal() {
        work?.cancel()
        stage = .reveal
        work = Task {
            await cancelPairing()
            startPairing(discoveryOnly: true)
        }
    }
SWIFT
sed -n -E '/^    (private )?func (cancelPairing|pairingFailed|pairingAdvanced|startPairing)\(/,/^    }$/p; /private let pairingWork = PairingBackgroundWork\(\)/p' "$demo/ProbeModel.swift" >> "$tmp/Retry.swift"
sed -n -E '/^    private var (pinPairingRetry|waitingForPeer):/,/^    }$/p; /^    private func (retryDiscovery|continueFromDiscovery|retryExpiredPairing|continueAfterModeCheck|endDiscovery|retryWaitingPairing|pair)\(/,/^    }$/p' "$demo/PhoneSetup.swift" >> "$tmp/Retry.swift"
cat >> "$tmp/Retry.swift" <<'SWIFT'
    func waitForAdvertisement(_ count: Int) async throws {
        for _ in 0..<500 {
            if calls == count && advertising && pairing { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Missing advertisement")
    }
    func check(_ missing: Bool) async throws {
        pair()
        try await waitForAdvertisement(1)
        precondition(waitingForPeer)
        if missing {
            retryDiscovery(.pairingModeMissing)
            try await waitForAdvertisement(2)
            precondition(pinPairingRetry && permissions == 1 && pairingAttempt == nil)
            discoveryStatus = .denied
            continueFromDiscovery()
            precondition(!pinPairingRetry && stage == .reveal)
            discoveryStatus = .stopped
            continueFromDiscovery()
            continueFromDiscovery()
        } else {
            pairingFailed(.backgroundExpired)
            await cancelPairing()
            await work?.value
            precondition(stage == .expired)
            retryExpiredPairing()
            retryExpiredPairing()
        }
        if interruption != .none {
            if missing { await work?.value }
            await work?.value
            precondition(calls == (missing ? 2 : 1) && permissions == 1 && refreshes == 0)
            precondition(!pairing && devices.map(\.id) == [42])
            if interruption == .cancel {
                precondition(stage == .welcome && !refreshOnStart)
                return
            }
            precondition(stage == .pair && refreshOnStart)
            interruption = .none
            phase = .active
            await Task.yield()
            precondition(!pairing && permissions == 1)
            retryWaitingPairing()
        }
        try await waitForAdvertisement(missing ? 3 : 2)
        precondition(!refreshOnStart)
        precondition(refreshes == 1 && waitingForPeer && permissions == 2 && devices.map(\.id) == [42])
        work?.cancel()
        await cancelPairing()
    }
    static func run() async throws {
        for interruption in [Interruption.none, .background, .cancel] {
            for missing in [true, false] {
                let test = Setup()
                test.interruption = interruption
                try await test.check(missing)
            }
        }
        let setup = Setup()
        setup.stage = .expired
        setup.status = .disconnected
        setup.pairedNow = true
        setup.retryExpiredPairing()
        setup.pairedNow = false
        setup.needsPairingSaveRecovery = true
        setup.retryExpiredPairing()
        setup.needsPairingSaveRecovery = false
        setup.phase = .background
        setup.retryExpiredPairing()
        precondition(setup.consentChecks == 0)
        setup.phase = .active
        setup.retryExpiredPairing()
        precondition(setup.consentChecks == 1 && setup.calls == 0)
        print("Missing mode, expiry, fresh advertisements, denial, double tap, saved state and route consent passed")
    }
}
@main struct Tests {
    static func main() async throws { try await Setup.run() }
}
SWIFT
swiftc -swift-version 6 "$tmp/Retry.swift" "$demo/SetupJourney.swift" "$demo/PairingHostLabel.swift" \
    Runtime/Sources/PhoneProbeCore/PairingAttempt.swift -o "$tmp/test"
"$tmp/test"
