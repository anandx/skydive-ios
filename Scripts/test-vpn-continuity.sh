#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Exercise the actual local check cleanup with deterministic route ownership.
sed -n '/^enum DiscoveryIssue:/,/^}/p' Examples/CellUseDemo/GlideReconnect.swift > "$tmp/check.swift"
sed -n '/^private extension DiscoveryIssue {/,/^}/p' Examples/CellUseDemo/GlideHome.swift >> "$tmp/check.swift"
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
    var restoreTask: Task<Void, Error>?
    var failRestore = false, interruptDuringRestore = false, waitForCancellation = false
    var restoring = false

    func confirm() async -> Bool { !cancelled }
    func restorePhone(confirmSwitch: () async -> Bool) async throws {
        guard await confirmSwitch() else { throw CancellationError() }
        if startsProfile { manualStartGeneration += 1 }
        if interruptDuringRestore { interrupted = true }
        if waitForCancellation {
            restoring = true
            try await Task.sleep(for: .seconds(2))
            preconditionFailure("Restore was not cancelled")
        }
        if failRestore { throw URLError(.timedOut) }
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
    var verified = 0
    func onVerified() { verified += 1 }
    func clearVPNWarning() {}
    func disconnect() { disconnected = true }

    static func run() async {
        let closingTest = Fixture()
        closingTest.closing = true
        await closingTest.check()
        precondition(!closingTest.running && !closingTest.stopped && closingTest.checks == 0)
        guard !closingTest.status.contains("Finish the current session") else {
            print("FAIL cleanup presented as an active session")
            exit(1)
        }
        closingTest.closing = false
        await Task.yield()
        precondition(closingTest.checks == 0)
        closingTest.running = true
        closingTest.selfTapPassed = true
        await closingTest.check()
        precondition(closingTest.passed && closingTest.submitted == 1)
        let activeTest = Fixture()
        activeTest.testing = true
        await activeTest.check()
        precondition(activeTest.status.contains("Finish the current session") && activeTest.checks == 0)

        for fresh in [true, false] {
            for success in [true, false] {
                let f = Fixture()
                f.startsProfile = fresh
                f.selfTapPassed = success
                await f.check()
                precondition(f.passed == success && f.stopped && f.verified == (success ? 1 : 0))
                precondition(f.recovery == (success ? .none : .verification))
                precondition(f.disconnected == (fresh && !success))
            }
        }
        for state in [PhoneSetupRecovery.none, .vpn, .pairAgain] {
            let f = Fixture()
            f.recovery = state
            f.selfTapPassed = true
            await f.check()
            precondition(f.passed && f.recovery == state && f.verified == (state == .none ? 1 : 0))
        }
        for backgrounded in [false, true] {
            let f = Fixture()
            f.failRestore = true
            f.interruptDuringRestore = backgrounded
            await f.check()
            precondition(f.status.hasPrefix(backgrounded ? "Check interrupted" : "Couldn’t connect"))
            precondition(!f.passed && f.stopped && !f.disconnected && f.submitted == 0 && f.verified == 0)
        }
        for fresh in [false, true] {
            for parentCancelled in [false, true] {
                let f = Fixture()
                f.startsProfile = fresh
                f.waitForCancellation = true
                let task = Task { await f.check() }
                while !f.restoring && f.running { await Task.yield() }
                precondition(f.restoring && f.restoreTask != nil)
                if parentCancelled {
                    task.cancel()
                } else {
                    f.interrupted = true
                    f.restoreTask?.cancel()
                }
                await task.value
                precondition(f.status.hasPrefix("Check interrupted") && f.restoreTask == nil)
                precondition(!f.passed && f.stopped && f.checks == 0 && f.submitted == 0)
                precondition(f.disconnected == fresh && f.verified == 0)
            }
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
            precondition(f.recovery == .verification && f.verified == 0)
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

# Finishing setup must never initiate a test tap or start sharing.
python3 - <<'PY'
from pathlib import Path
home = Path("Examples/CellUseDemo/GlideHome.swift").read_text()
setup = Path("Examples/CellUseDemo/PhoneSetup.swift").read_text()
sheet = home.split('.sheet(isPresented:$setup',1)[1].split('.sheet(',1)[0]
assert 'PhoneSetup(' in sheet and 'PhoneTapCheck(' not in sheet and 'startSession()' not in sheet
assert 'onFirstReady' not in setup and 'SetupTapPanel' not in home
assert 'if ready && !localTest && !settings && !reconnectOnOpen { phoneIssue = nil }' in home
assert home.index('model.phoneReady && (!reconnectOnOpen || verifiedReconnect)') < home.index('reconnectOnOpen = false', home.index('onDismiss:{',home.index('.sheet(isPresented:$setup')))
assert "PhoneTapCheck(model:model, onVerified:rememberVerifiedRoute)" in home
assert home.count("onVerified:rememberVerifiedRoute") == 2
verified = home.split("private func rememberVerifiedRoute() {", 1)[1].split("\n    }", 1)[0]
assert "phoneIssue = nil" in verified and "model.localConnection.rememberRoute()" in verified
assert 'case .tapCheck: PhoneTapCheck(model: model, onVerified: onVerified)' in home
PY

# Exercise the actual recovery visibility and button action without a device.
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
    var requiresAccessRecheck = false, showVPNWarning = false, active = false, setup = false
    var cellularStep: Int?, reconnect: Int?
    var showSessionHelp = false
    var account: Home { self }
    var live: Home { self }
    var problem = "", message = "", restoreFailed = false, localTest = false
    var phoneIssue: Int?
    var action: (() -> Void)?
    func Button(_ label: String, action: @escaping () -> Void) {
        precondition(label == "Test phone control")
        self.action = action
    }
SWIFT
home=Examples/CellUseDemo/GlideHome.swift
sed -n '/^    private var hasPhone:/p; /^    private var canStart:/p; /^    private var resumingSetup:/,/^    }$/p; /^    private var actionTitle:/,/^    }$/p' "$home" >> "$tmp/offer.swift"
sed -n '/^    private var offerSessionTest: Bool {/,/^    }$/p' "$home" >> "$tmp/offer.swift"
echo '    var title: String { actionTitle }; var resume: Bool { resumingSetup }; func render() { action = nil; if offerSessionTest {' >> "$tmp/offer.swift"
sed -n '/} else if offerSessionTest {/ { n; p; }' "$home" >> "$tmp/offer.swift"
cat >> "$tmp/offer.swift" <<'SWIFT'
    } }
}
let home = Home()
func expectOffer(_ expected: Bool) {
    home.render()
    precondition((home.action != nil) == expected && !home.localTest)
}
precondition(home.title == "Start sharing" && !home.resume)
home.returning = false
precondition(home.title == "Set up phone control")
home.returning = true
home.phoneReady = true
for issue in [DiscoveryIssue.verificationFailed, .verificationRejected, .vpnDisconnected] {
    let reason = PhoneSetupRecovery(issue:issue)!
    home.recovery = PhoneSetupRecovery(rawValue:reason.rawValue)!
    precondition(home.title == "Resume setup" && home.resume)
    expectOffer(issue == .verificationFailed)
    home.skydiveAccessDenied = true
    precondition(home.title == "Check access again" && !home.resume)
    expectOffer(false)
    home.showSessionHelp = true
    precondition(home.title == "Troubleshoot session" && !home.resume)
    home.showSessionHelp = false
    home.skydiveAccessDenied = false
    home.showVPNWarning = true
    precondition(!home.resume)
    expectOffer(false)
    home.showVPNWarning = false
}
precondition(PhoneSetupRecovery(issue:.verificationRejected) == .pairAgain)
precondition(PhoneSetupRecovery(issue:.vpnDisconnected) == .vpn)
precondition(PhoneSetupRecovery(issue:.localNetworkDenied) == nil)
home.phoneReady = false
home.recovery = .none
precondition(home.title == "Start sharing" && !home.resume)
expectOffer(false)
home.message = "SkyPhone couldn’t read your screen."
expectOffer(true)
for key in [\Home.active, \.setup, \.checkingAccess, \.skydiveAccessDenied,
            \.requiresAccessRecheck, \.needsAccessDecision, \.showVPNWarning] {
    home[keyPath:key] = true
    expectOffer(false)
    home[keyPath:key] = false
}
home.reconnect = 1
expectOffer(false)
home.reconnect = nil
home.message = ""
expectOffer(false)
home.problem = "Couldn’t reach this iPhone."
expectOffer(false)
home.restoreFailed = true
expectOffer(true)
home.action?()
precondition(home.localTest)
print("Optional session test visibility and explicit presentation passed")
SWIFT
swift "$tmp/offer.swift"
python3 - <<'PY'
from pathlib import Path
home = Path("Examples/CellUseDemo/GlideHome.swift").read_text()
panel = home.split('private struct PhoneTapCheck:',1)[1].split('private func check() async',1)[0]
assert '@State private var running = false' in panel
assert panel.count('running = true') == 1
assert 'Button {' in panel.split('running = true')[0].split('VStack(spacing: 12)')[-1]
assert 'if running { await check() }' in panel and 'runSelfTap(' not in panel
PY

# Test the actual Settings copy independently from the transport.
sed -n '/^enum DiscoveryIssue: /,/^}/p' "$src/GlideReconnect.swift" > "$tmp/guidance.swift"
sed -n '/^private extension DiscoveryIssue {/,/^}/p' "$src/GlideHome.swift" >> "$tmp/guidance.swift"
cat >> "$tmp/guidance.swift" <<'SWIFT'
let issues: [DiscoveryIssue] = [.verificationFailed, .verificationRejected, .noResponse,
                                .localNetworkDenied, .browserStopped, .vpnDisconnected]
for issue in issues {
    precondition(issue.phoneTestGuidance.contains("pair again") == (issue == .verificationRejected))
}
// The diagnostic stays visible after Wi-Fi rejoins.
precondition(DiscoveryIssue.verificationFailed.phoneTestGuidance.contains("Run test while connected to Wi-Fi"))
precondition(DiscoveryIssue.localNetworkDenied.phoneTestGuidance.contains("Local Network"))
SWIFT
swift "$tmp/guidance.swift"
