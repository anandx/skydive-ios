#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
src=Examples/CellUseDemo
# Compile the real monitor, then substitute only its snapshots for deterministic tests.
sed '/^struct CellularStartupView/,$d' "$src/CellularStartup.swift" > "$tmp/path.swift"
swiftc -swift-version 6 -typecheck "$tmp/path.swift"
sed '/^        static func sample()/,/^        }$/c\
        @MainActor static func sample() async -> Self { await Task.yield(); let path = Fixture.path; Fixture.afterSample?(); return path }
' "$tmp/path.swift" > "$tmp/tests.swift"
cat >> "$tmp/tests.swift" <<'SWIFT'
@main @MainActor final class Fixture {
    static var afterSample: (() -> Void)?
    var cellularPathRevision: UInt64 = 0
    static var path = CellularStartup.Path.unknown
    enum SkyPhoneAnalytics {
        enum Gate { case start, blocked }
        enum Reason { case restoreFailed }
        static func gate(_ gate: Gate, reason: Reason? = nil) {}
        @MainActor struct SessionAttempt {
            enum Path { case standard, cellularResume }
            enum Exit { case userCancelled, backgrounded, restoreInterrupted, restoreFailed, vpnDismissed,
                             inactiveTimeout, eligibilityChanged, cellularRecovery }
            static var exits = [Exit]()
            init(_ path: Path) {}
            func interrupted(_ exit: Exit) { Self.exits.append(exit) }
        }
    }
    var startCancellation: SkyPhoneAnalytics.SessionAttempt.Exit?
    var canStart = true, alwaysNotify = false
    var explainNotifications = false
    var UNUserNotificationCenter: Fixture { self }
    func current() -> Fixture { self }
    func notificationSettings() async -> Fixture { self }
    enum Authorization { case allowed, notDetermined }
    let authorizationStatus = Authorization.allowed
    var vpnChoice: Fixture { self }
    enum Recovery { case vpn }
    var recovery: Recovery?
    func confirm() async -> Bool { false }
    func recover(_ model: Fixture) async -> Bool { false }
    func clearSessionMessage() {}
    var reuse = false, decline = false, interrupted = false
    func resumeCellularLink() async throws -> Bool {
        if interrupted { throw CancellationError() }
        return reuse
    }
    func restorePhone(confirmSwitch: @MainActor () async -> Bool,
                      onConflict: @MainActor (Fixture) async -> Bool, check: (PhoneCheck) -> Void) async throws {
        if decline, !(await confirmSwitch()) { throw CancellationError() }
        try await restorePhone()
    }
    enum Phase { case active, inactive, background }
    enum Status { case connected, disconnected }
    enum GlideReconnectError: Error { case tunnel }
    var phase = Phase.active, status = Status.connected
    var UIApplication: Fixture { self }
    var shared: Fixture { self }
    var applicationState: Phase { phase }
    var cellularStep: CellularStartup? = .pause
    var cellularMessage = "", problem = ""
    var phoneIssue: Int?
    var retainedWiFiRetry = false, usingExistingRoute = false
    enum PhoneCheck { case discovery, firstFrame }
    enum DiscoveryIssue: Error { case verificationFailed }
    var failureStage: PhoneCheck?
    var verificationCode = "timeout"
    @MainActor final class UserDefaults {
        static let standard = UserDefaults()
        var saved = "fixture"
        func string(forKey key:String) -> String? { key == "glide.lastPhone" ? saved : nil }
    }
    var duringVerification: (() -> Void)?
    func verification(for id:String) async -> (Int,String)? {
        duringVerification?()
        return (0,verificationCode)
    }
    func restorePhone(check: (PhoneCheck) -> Void) async throws {
        if let failureStage {
            opens += 1
            check(failureStage)
            throw DiscoveryIssue.verificationFailed
        }
        try await restorePhone()
    }
    var restoreFailed = false
    var reconnect: Task<Void,Never>?
    var model: Fixture { self }
    var live: Fixture { self }
    var account: Fixture { self }
    var localConnection: Fixture { self }
    var closing = false, active = false, discoveryActive = false, hasSession = false
    var checkingAccess = false, busy = false, signedIn = true, skydiveAccessDenied = false
    var needsAccessDecision = false, needsInitialCheck = false, backgrounded = false
    var readyToStream = false, fail = false
    var opens = 0, starts = 0
    func stop() async { hasSession = false; readyToStream = false }
    func restorePhone() async throws {
        opens += 1
        if interruptRestore { phase = .inactive }
        if fail { throw GlideReconnectError.tunnel }
        hasSession = true
        readyToStream = true
    }
    var interruptRestore = false
    var reusable = false
    func allowCellularRestart() { reusable = true }
    func checkVPNReachability() {}
    func usage() async {}
    typealias Attempt = SkyPhoneAnalytics.SessionAttempt
    func start(_ model:Fixture,_ account:Fixture,meter:Task<Void,Never>,tappedAt:Double,attempt:Attempt) { starts += 1 }
SWIFT
sed -n '/^    private func waitForActiveStart()/,/^    private func startSession(/{ /private func startSession(/!p; }' "$src/GlideHome.swift" >> "$tmp/tests.swift"
# Exercise the production saved-start path through handoff. Omit only the
# detailed discovery error UI, which requires the device framework.
sed -n '/^    private func startSession(/,/^                exit = .restoreFailed/p' "$src/GlideHome.swift" >> "$tmp/tests.swift"
cat >> "$tmp/tests.swift" <<'SWIFT'
            }
        }
    }
    func tap(_ value: CellularStartup.Path) async {
        Fixture.path = value
        continueCellularStartup()
        await reconnect?.value
    }
    static func main() async {
        // A Wi-Fi interface can come up while the default route is still LTE.
        var joining = RouteObservation()
        joining.update(wifi:true, path:.cellularOnly, at:0)
        precondition(joining.hint(at:0.92) == .checking)
        joining.update(path:.wifi, at:3.94)
        precondition(joining.hint(at:3.94) == .retry)
        joining.update(wifi:false, path:.cellularOnly, at:4)
        joining.update(wifi:true, at:5)
        precondition(!joining.canTap(at:12.99))
        precondition(joining.hint(at:13) == .waiting && joining.canTap(at:13))
        for d in RouteObservation.Default.allCases {
            for order in [true,false] {
                var p = RouteObservation()
                if order { p.update(path:d,at:0) }
                p.update(wifi:true,at:0)
                if !order { p.update(path:d,at:0) }
                precondition(p.canTap(at:0) == (d == .wifi))
                precondition(p.canTap(at:0,recovering:false))
                p.update(wifi:true,path:d,at:7.99)
                precondition(p.canTap(at:8))
                precondition((p.hint(at:8) == .retry) == (d == .wifi))
                p.update(path:.wifi,at:8.05)
                precondition(p.hint(at:8.05) == .retry)
                p.update(wifi:false,at:8.1)
                precondition(p.hint(at:8.1) == .original && p.canTap(at:8.1))
            }
        }
        for scenario in ["cancelDuringCheck","changedPhone","backgrounded","routeLost"] {
            let f = Fixture()
            path = .wifi
            f.failureStage = .discovery
            f.duringVerification = { [unowned f] in
                switch scenario {
                case "changedPhone": UserDefaults.standard.saved = "another"
                case "backgrounded": f.backgrounded = true
                case "routeLost": f.status = .disconnected
                default: f.cancelCellularStartup()
                }
            }
            f.continueCellularStartup(true)
            await f.reconnect?.value
            precondition(!f.retainedWiFiRetry && f.cellularStep == nil && f.opens == 1 && f.starts == 0)
            UserDefaults.standard.saved = "fixture"
        }
        for scenario in ["success","repeat","cancel","stable","rejected","shared","frame"] {
            let f = Fixture()
            path = .wifi
            f.failureStage = scenario == "frame" ? .firstFrame : .discovery
            f.usingExistingRoute = scenario == "shared"
            if scenario == "rejected" { f.verificationCode = "rejected" }
            f.continueCellularStartup(scenario != "stable")
            await f.reconnect?.value
            precondition(f.opens == 1 && f.starts == 0)
            if ["stable","rejected","shared","frame"].contains(scenario) {
                precondition(f.cellularStep == nil)
                continue
            }
            precondition(f.cellularStep == .pause && f.retainedWiFiRetry)
            if scenario == "cancel" {
                f.cancelCellularStartup()
                precondition(f.cellularStep == nil && f.opens == 1)
                continue
            }
            if scenario == "success" { f.failureStage = nil }
            f.continueCellularStartup(true)
            await f.reconnect?.value
            precondition(f.opens == 2 && f.starts == 0)
            precondition(scenario == "success" ? f.cellularStep == .resume : f.cellularStep == nil)
        }
        let retry = CellularStartup.pause.guidance(wifi: true)
        precondition(retry.title == "Retry on Wi-Fi" && retry.note == nil)
        precondition(!retry.steps.contains("Airplane"))
        let offline = CellularStartup.pause.guidance(wifi: false)
        precondition(offline.title == CellularStartup.pauseTitle && offline.note == CellularStartup.pauseNote)
        precondition(offline.steps.hasPrefix("Join Wi-Fi") && offline.steps.contains("Turn off Cellular Data"))
        precondition(offline.note!.contains("back on") && offline.note!.contains("interrupts calls"))
        let online = CellularStartup.resume.guidance(wifi: true)
        precondition(!online.steps.contains("Airplane") && online.steps.contains("Start sharing"))
        let restore = CellularStartup.resume.guidance(wifi: false)
        precondition(restore.steps.contains("If you’re offline"))
        precondition(online.note == restore.note && online.note!.contains("microphone"))
        typealias Path = CellularStartup.Path
        precondition(Path(wifi:true,cellular:true) == .wifi)
        precondition(Path(wifi:false,cellular:true) == .cellular)
        precondition(Path(wifi:false,cellular:false) == .offline)
        precondition(Path(wifi:nil,cellular:true) == .unknown)
        for status in ["transport","timeout","unreachable"] { precondition(CellularStartup.eligible(status)) }
        for status in ["rejected","failed","succeeded","started",nil] { precondition(!CellularStartup.eligible(status)) }
        for reason in ["overlay", "interrupted", "cancel", "background", "denied", "vpn", "failed", "saved"] {
            let f = Fixture()
            f.cellularStep = nil
            f.interruptRestore = true
            f.interrupted = reason == "interrupted"
            f.decline = reason == "vpn"
            f.fail = reason == "failed"
            f.reuse = reason == "saved"
            Attempt.exits = []
            f.startSession()
            f.startSession()
            if !f.interrupted && !f.decline && !f.fail && !f.reuse {
                while f.opens == 0 { await Task.yield() }
                precondition(f.hasSession && f.starts == 0 && f.reconnect != nil, reason)
                if reason == "cancel" || reason == "background" {
                    f.startCancellation = reason == "cancel" ? .userCancelled : .backgrounded
                    f.reconnect?.cancel()
                }
                if reason == "denied" { f.signedIn = false }
                f.phase = .active
            }
            await f.reconnect?.value
            let expected: [Attempt.Exit] = switch reason {
            case "interrupted": [.restoreInterrupted]
            case "cancel": [.userCancelled]
            case "background": [.backgrounded]
            case "denied": [.eligibilityChanged]
            case "vpn": [.vpnDismissed]
            case "failed": [.restoreFailed]
            default: []
            }
            if f.interrupted { precondition(f.problem.contains("Start sharing")) }
            precondition(Attempt.exits == expected && f.starts == (expected.isEmpty ? 1 : 0), reason)
            if reason == "cancel" || reason == "background" {
                precondition(!f.hasSession)
                f.interruptRestore = false
                f.startSession()
                await f.reconnect?.value
                precondition(f.starts == 1 && f.opens == 2 && Attempt.exits == expected)
            }
        }
        let transient = Fixture()
        transient.interruptRestore = true
        Fixture.path = .offline
        transient.continueCellularStartup()
        while transient.opens == 0 { await Task.yield() }
        precondition(transient.hasSession && transient.starts == 0, "discarded restored phone while inactive")
        transient.phase = .active
        await transient.reconnect?.value
        precondition(transient.cellularStep == .resume && transient.starts == 0)
        await transient.tap(.cellular)
        precondition(transient.starts == 1 && transient.opens == 1)
        let ok = Fixture()
        await ok.tap(.cellular)
        precondition(ok.cellularMessage.contains("Airplane Mode") && ok.cellularMessage.contains("Cellular Data"))
        await ok.tap(.unknown)
        precondition(ok.opens == 0)
        await ok.tap(.offline)
        precondition(ok.opens == 1 && ok.starts == 0 && ok.cellularStep == .resume)
        await ok.tap(.offline)
        precondition(ok.starts == 0 && ok.cellularMessage.contains("Start sharing"))
        await ok.tap(.cellular)
        await ok.tap(.cellular)
        precondition(ok.reusable && ok.starts == 1 && ok.cellularStep == nil)
        for retryPath in [CellularStartup.Path.wifi, .offline] {
            let failed = Fixture()
            failed.fail = true
            await failed.tap(retryPath)
            precondition(failed.starts == 0 && failed.cellularStep == nil && !failed.hasSession)
            precondition(failed.problem.contains("Airplane Mode") == (retryPath == .offline))
            precondition(failed.problem.contains("Check your Wi-Fi") == (retryPath == .wifi))
        }
        let wifi = Fixture()
        await wifi.tap(.wifi)
        await wifi.tap(.wifi)
        precondition(!wifi.reusable && wifi.starts == 1)
        for reason in ["stale","denied","vpn","cancel","duringCheck","failed"] {
            let f = Fixture()
            f.fail = reason == "failed"
            await f.tap(.offline)
            switch reason {
            case "stale": f.readyToStream = false
            case "denied": f.skydiveAccessDenied = true
            case "vpn": f.status = .disconnected
            case "cancel":
                f.cancelCellularStartup()
                precondition(f.problem.contains("turn off Airplane Mode") && f.problem.contains("Cellular Data back on"))
            case "duringCheck": f.continueCellularStartup(); f.cancelCellularStartup()
            default: break
            }
            await f.reconnect?.value
            await f.tap(.cellular)
            precondition(f.starts == 0 && !f.hasSession && f.cellularStep == nil, reason)
            if reason == "stale" { precondition(f.restoreFailed) }
        }
        // The route can change even if the interruption finishes before sample() returns.
        for scenario in ["offline", "wifi", "cellular", "twice", "inactive", "cancel"] {
            let f = Fixture()
            await f.tap(.offline)
            var reads = 0
            afterSample = {
                reads += 1
                guard reads == 1 || scenario == "twice" else { return }
                f.cellularPathRevision &+= 1
                path = scenario == "wifi" ? .wifi : scenario == "cellular" ? .cellular : .offline
                if scenario == "cancel" { f.cancelCellularStartup() }
                if scenario == "inactive" {
                    f.phase = .inactive
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(75))
                        f.phase = .active
                    }
                }
            }
            await f.tap(scenario == "wifi" ? .cellular : .wifi)
            afterSample = nil
            precondition(reads == (scenario == "cancel" ? 1 : 2), scenario)
            precondition(f.starts == (["wifi", "cellular"].contains(scenario) ? 1 : 0), scenario)
            precondition(f.reusable == (scenario == "cellular"), scenario)
            if ["offline", "inactive"].contains(scenario) { precondition(f.cellularStep == .resume) }
            if ["twice", "cancel"].contains(scenario) { precondition(!f.hasSession) }
        }
        print("Cellular startup passed: path selection, retry eligibility, offline control, explicit voice, cancellation, failure and stale-state guards.")
    }
}
SWIFT
swiftc -swift-version 6 -parse-as-library "$tmp/tests.swift" -o "$tmp/tests"
"$tmp/tests"

# Both entry points must explain the same offline retry and call interruption.
for key in pauseTitle pauseSteps pauseNote; do
    grep -Fq "CellularStartup.$key" "$src/PhoneSetup.swift"
    grep -Fq "CellularStartup.$key" "$src/CellularStartup.swift"
done
grep -Fq 'CellularStartup.restoreHint' "$src/PhoneSetup.swift"
grep -Fq 'Airplane Mode interrupts calls' "$src/CellularStartup.swift"
grep -Fq 'Retry connection while still offline' "$src/CellularStartup.swift"
