#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Exercise the actual local check cleanup with deterministic route ownership.
sed -n '/^enum DiscoveryIssue:/,/^}/p' Examples/CellUseDemo/GlideReconnect.swift > "$tmp/check.swift"
sed -n '/^enum PhoneSetupRecovery:/,/^}/p' Examples/CellUseDemo/PhoneSetup.swift >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
import Foundation
enum SkyPhoneAnalytics { static func tapCheck(_ outcome: String) {} }
@MainActor final class Fixture {
    enum Phase { case active }
    var phase = Phase.active
    var running = true, passed = false, interrupted = false, status = ""
    struct Session {
        struct Device {
            struct ID { var rawValue = "phone-a" }
            var id = ID()
        }
        var device = Device()
        var id = 1
    }
    var session: Session? = Session()
    var lastPhone: String? = "phone-a"
    var recovery = PhoneSetupRecovery.verification
    var onTap: (() -> Void)?
    var target = 0
    var model: Fixture { self }
    var localConnection: Fixture { self }
    var vpnChoice: Fixture { self }
    var agentRun: Fixture? { nil }
    var latestFrame: Fixture? { self }
    var metadata: Fixture { self }
    var receivedAt: Date { .distantFuture }
    var active = false, pairing = false, closing = false, testing = false
    var manualStartGeneration: UInt64 = 12
    var selfTapPassed = false, startsProfile = false, cancelled = false
    var message = "", lastSelfTapBlocker: String?
    var disconnected = false, stopped = false
    func confirm() async -> Bool { !cancelled }
    func restorePhone(confirmSwitch: () async -> Bool) async throws {
        guard await confirmSwitch() else { throw CancellationError() }
        if startsProfile { manualStartGeneration += 1 }
    }
    var challenge = "01234567"
    var checks = 0, submitted = 0, misses = 0
    var replaceChallenge = false
    func runSelfTap(target: Int) {
        checks += 1
        if checks <= misses {
            lastSelfTapBlocker = "markerNotFound"
            if replaceChallenge { challenge = "76543210" }
            return
        }
        submitted += 1
        onTap?()
        if misses > 0 { selfTapPassed = true }
        lastSelfTapBlocker = selfTapPassed ? nil : "unverified"
    }
    func cancelSelfTap() {}
    func stop() async { stopped = true }
    func clearVPNWarning() {}
    func disconnect() { disconnected = true }

    static func run() async {
        for fresh in [true, false] {
            for success in [true, false] {
                let f = Fixture()
                f.startsProfile = fresh
                f.selfTapPassed = success
                await f.check()
                precondition(f.passed == success && f.stopped)
                precondition(f.recovery == (success ? .none : .verification))
                precondition(f.disconnected == (fresh && !success))
            }
        }
        for state in [PhoneSetupRecovery.none, .vpn, .pairAgain] {
            let f = Fixture()
            f.recovery = state
            f.selfTapPassed = true
            await f.check()
            precondition(f.passed && f.recovery == state)
        }
        let changes: [(Fixture) -> Void] = [
            { $0.lastPhone = "phone-b" }, { $0.session?.device.id.rawValue = "phone-b" },
            { $0.session?.id = 2 }, { $0.session = nil }, { $0.challenge = "other" },
            { $0.interrupted = true }, { $0.closing = true }
        ]
        for change in changes {
            let f = Fixture()
            f.selfTapPassed = true
            f.onTap = { [unowned f] in change(f) }
            await f.check()
            precondition(f.recovery == .verification)
        }
        let newer = Fixture()
        newer.selfTapPassed = true
        newer.onTap = { [unowned newer] in newer.recovery = .pairAgain }
        await newer.check()
        precondition(newer.recovery == .pairAgain)
        for missing in 1...3 {
            let f = Fixture()
            f.misses = missing
            await f.check()
            precondition(f.checks == min(3,missing+1))
            precondition(f.passed == (missing < 3))
            precondition(f.recovery == (missing < 3 ? .none : .verification))
            precondition(f.submitted == (missing < 3 ? 1 : 0))
            if missing == 3 { precondition(f.status.contains("No tap was sent")) }
        }
        let changed = Fixture()
        changed.misses = 1
        changed.replaceChallenge = true
        await changed.check()
        precondition(changed.checks == 1 && changed.submitted == 0 && !changed.passed)
        let noAck = Fixture()
        await noAck.check()
        precondition(noAck.checks == 1 && noAck.submitted == 1 && !noAck.passed)
        let cancel = Fixture()
        cancel.cancelled = true
        await cancel.check()
        precondition(!cancel.passed && !cancel.disconnected && cancel.recovery == .verification)
    }
SWIFT
sed -n '/^    private func check() async {/,/^    }$/p' Examples/CellUseDemo/GlideHome.swift >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
}
@main struct Main {
    static func main() async {
        await Fixture.run()
        print("VPN continuity checks passed")
    }
}
SWIFT
swiftc -swift-version 6 -parse-as-library "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"

# Test interrupted setup and access precedence using the production state and action.
src=Examples/CellUseDemo
sed -n '/^enum DiscoveryIssue:/,/^}/p' "$src/GlideReconnect.swift" > "$tmp/offer.swift"
sed -n '/^enum PhoneSetupRecovery:/,/^}/p' "$src/PhoneSetup.swift" >> "$tmp/offer.swift"
cat >> "$tmp/offer.swift" <<'SWIFT'
final class Home {
    var returning = true, phoneReady = false, signedIn = true, busy = false, checkingAccess = false
    var model: Home { self }
    var recovery = PhoneSetupRecovery.none
    var availability: Availability?
    enum Availability { case unavailable }
    var needsInitialCheck = false, skydiveAccessDenied = false, needsAccessDecision = false
    var showVPNWarning = false, active = false
    var reconnect: Bool?, cellularStep: Bool?
    var account: Home { self }
    var live: Home { self }
SWIFT
home=Examples/CellUseDemo/GlideHome.swift
sed -n '/^    private var hasPhone:/p; /^    private var canStart:/p; /^    private var resumingSetup:/,/^    }$/p; /^    private var actionTitle:/,/^    }$/p' "$home" >> "$tmp/offer.swift"
cat >> "$tmp/offer.swift" <<'SWIFT'
    var title: String { actionTitle }
    var resume: Bool { resumingSetup }
}
let home = Home()
precondition(home.title == "Start session" && !home.resume)
home.returning = false
precondition(home.title == "Set up phone control")
home.returning = true
home.phoneReady = true
for issue in [DiscoveryIssue.verificationFailed, .verificationRejected, .vpnDisconnected] {
    let reason = PhoneSetupRecovery(issue:issue)!
    home.recovery = PhoneSetupRecovery(rawValue:reason.rawValue)!
    precondition(home.title == "Resume setup" && home.resume)
    home.skydiveAccessDenied = true
    precondition(home.title == "Check access again" && !home.resume)
    home.skydiveAccessDenied = false
    home.showVPNWarning = true
    precondition(!home.resume)
    home.showVPNWarning = false
}
precondition(PhoneSetupRecovery(issue:.verificationRejected) == .pairAgain)
precondition(PhoneSetupRecovery(issue:.vpnDisconnected) == .vpn)
precondition(PhoneSetupRecovery(issue:.localNetworkDenied) == nil)
home.phoneReady = false
home.recovery = .none
precondition(home.title == "Start session" && !home.resume)
SWIFT
swiftc -swift-version 6 "$tmp/offer.swift" -o "$tmp/offer"
"$tmp/offer"
