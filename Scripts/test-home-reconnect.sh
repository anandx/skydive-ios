#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Exercise the production decisions with a scripted route. Never change a real VPN.
cat > "$tmp/check.swift" <<'SWIFT'
import Foundation
@MainActor enum ExistingLocalRoute {
    struct Route: Equatable { let index: UInt32; let address: UInt32 }
    static var selected: Route? = Route(index:1,address:inet_addr("10.7.0.2"))
    static var active: Set<UInt32> = [1]
    static var responds = false
    static var onProbe: (() -> Void)?
    static func current() -> Route? { selected }
    static func activeTunnels() throws -> Set<UInt32> { active }
    static func verify() async -> Route? { onProbe?(); return responds ? selected : nil }
}
struct TunnelConfiguration {
    static let standard = Self()
    let interfaceAddress = "10.7.0.2"
}
@MainActor final class Tunnel {
    var busy = false, cancelled = false
    enum Status { case connected, disconnected }
    var status = Status.connected
    var sharedRoute: ExistingLocalRoute.Route?
    var renewals = 0
    var elapsed = 0
    var tick: (Int) -> Void = { _ in }
    func advance(_ milliseconds: Int) async throws {
        elapsed += milliseconds
        tick(elapsed)
        try Task.checkCancellation()
    }
    func renewStalledRoute(until: ContinuousClock.Instant, eligible: @MainActor () -> Bool) async throws -> Bool {
        precondition(eligible())
        renewals += 1
        return true
    }
SWIFT
sed -n -e 's/Task.sleep(for: .milliseconds(delay))/advance(delay)/' -e '/^    private var previousRoute:/,/^    \/\/\/ Saves the profile/p' Sources/CellUseTunnel/CellUseTunnelController.swift >> "$tmp/check.swift"
echo '}' >> "$tmp/check.swift"
sed -n '/^enum HomeReconnect:/,/^}/p; /^enum PhoneCheck:/,/^}/p' Examples/CellUseDemo/GlideReconnect.swift >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
@MainActor final class Home {
    var returning = true, signedIn = true, closing = false, active = false
    var setup = false, verifiedReconnect = false, localTest = false, settings = false
    var reconnect: Int?, cellularStep: Int?, phoneIssue: Int?
    var live: Home { self }
    var model: Home { self }
    var account: Home { self }
    var recovery = Recovery.none
    enum Recovery { case none, verification }
    var problem = "", message = ""
    enum End { case phoneDisconnected, sharingCancelled, sharingBackgrounded, sharingStopped, sharingPickerTimeout, sharingPanelTimeout, sharingFirstFrameTimeout, serviceError }
    func stop(_ end: End) {
        message = "failure"
SWIFT
src=Examples/CellUseDemo
sed -n '/^        sharingInterrupted = \[/p; /^        phoneDisconnected = end/p; /^        sharingTimedOut = \[/p' "$src/GlideLive.swift" >> "$tmp/check.swift"
echo '    }' >> "$tmp/check.swift"
sed -n '/^    private(set) var sharingTimedOut/,/^    func clearSessionMessage()/p; /^    func clearSessionMessage()/,/^    }$/ { /func clearSessionMessage/!p; }' "$src/GlideLive.swift" >> "$tmp/check.swift"
sed -n '/^    private var canRememberHomeRoute:/,/^    }$/p; /^    private var watchingHomeRoute:/,/^    }$/p; /^    private func rememberVerifiedRoute/,/^    }$/p' "$src/GlideHome.swift" >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
    enum Phase { case active, inactive }
    enum UIApplication { static let shared = UIApplicationState() }
    struct UIApplicationState { let applicationState = Phase.active }
    struct NEVPNConnection { let status: Tunnel.Status }
    var phase = Phase.active, backgrounded = false
    let localConnection = Tunnel()
    func receive(_ note: Notification) -> Bool {
SWIFT
sed -n '/publisher(for: .NEVPNStatusDidChange)/,/routeEventWarning/ { /guard phase/,/returnedToDifferentRoute()/ { s/else { return }/else { return false }/; p; }; }' "$src/GlideHome.swift" >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
        return true
    }
    func setupVerified(reconnectOnOpen: Bool) {
SWIFT
sed -n '/PhoneSetup(model:model,continueToNotifications:.*onConnectionVerified: {/,/^                    })/ { /^                        /p; }' "$src/GlideHome.swift" >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
    }
    func verified() { rememberVerifiedRoute() }
    var watching: Bool { watchingHomeRoute }
    var remembers: Bool { canRememberHomeRoute }
}
SWIFT
sed -n '/^enum DiscoveryIssue:/,/^}/p' "$src/GlideReconnect.swift" >> "$tmp/check.swift"
sed -n '/^enum PhoneSetupRecovery:/,/^}/p' "$src/PhoneSetup.swift" >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
final class StartFailure {
    var returning = true, recovery = PhoneSetupRecovery.none, problem = ""
    var phoneIssue: HomeReconnect?
SWIFT
sed -n '/^    private func handleDiscoveryFailure(/,/^    }$/p' "$src/GlideHome.swift" >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
    func check(_ issue: DiscoveryIssue, saved: String? = "phone") {
        handleDiscoveryFailure(issue, savedPhone: saved)
    }
}
@MainActor func exercise() async throws {
    typealias Route = ExistingLocalRoute
    let dropped = StartFailure()
    dropped.check(.vpnDisconnected)
    precondition(dropped.phoneIssue == .routeChanged && dropped.recovery == .none && dropped.problem.isEmpty)
    for saved in [nil, "", "phone"] as [String?] {
        let setup = StartFailure()
        setup.returning = saved != "phone"
        setup.check(.vpnDisconnected, saved: saved)
        precondition(setup.recovery == .vpn && setup.phoneIssue == nil)
    }
    let declined = StartFailure()
    declined.recovery = .vpn
    declined.check(.vpnDisconnected)
    precondition(declined.recovery == .vpn && declined.phoneIssue == nil)
    let rejected = StartFailure()
    rejected.check(.verificationRejected)
    precondition(rejected.recovery == .pairAgain && rejected.phoneIssue == nil)
    let denied = StartFailure()
    denied.check(.localNetworkDenied)
    precondition(!denied.problem.isEmpty && denied.phoneIssue == nil)
    let home = Home()
    home.closing = true
    precondition(home.watching)
    home.stop(.sharingPickerTimeout)
    precondition(home.watching && !home.message.isEmpty)
    home.setup = true
    precondition(!home.remembers && !home.watching)
    home.verifiedReconnect = true
    precondition(home.remembers && !home.watching)
    home.setup = false
    home.verifiedReconnect = false
    precondition(home.watching)
    home.settings = true
    precondition(!home.watching && home.remembers)
    home.active = true
    precondition(!home.remembers)
    home.active = false
    home.phoneIssue = 1
    precondition(!home.remembers)
    home.phoneIssue = nil
    home.clearSharingTimeout()
    home.settings = false
    home.localTest = true
    home.phoneIssue = 1
    precondition(!home.remembers && !home.watching)
    home.phoneIssue = nil
    precondition(home.remembers && !home.watching)
    home.localTest = false
    precondition(home.watching && home.message.isEmpty)
    home.stop(.phoneDisconnected)
    precondition(home.phoneDisconnected)
    home.clearSharingTimeout()
    precondition(!home.phoneDisconnected && home.message.isEmpty)
    for end in [Home.End.sharingCancelled, .sharingBackgrounded, .sharingStopped] {
        home.stop(end)
        precondition(home.reconnectMessage == nil && !home.message.isEmpty)
    }
    home.stop(.serviceError)
    precondition(home.reconnectMessage == "failure")
    home.clearSharingTimeout()
    precondition(home.watching && home.message == "failure")
    home.phoneIssue = 1
    precondition(!home.watching && home.message == "failure")
    home.phoneIssue = nil
    home.active = true
    precondition(!home.watching)
    home.active = false
    home.problem = "Setup failed"
    precondition(!home.watching)
    home.problem = ""
    home.signedIn = false
    precondition(!home.watching)
    home.signedIn = true
    precondition(home.watching && home.message == "failure")

    // The replacement route can drop after verification but before Done.
    let completed = Home()
    completed.setup = true
    completed.phoneIssue = 1
    completed.setupVerified(reconnectOnOpen:true)
    precondition(completed.verifiedReconnect && !completed.watching)
    completed.localConnection.status = .disconnected
    completed.setup = false
    completed.phoneIssue = nil
    completed.verifiedReconnect = false
    let missedLoss = await completed.localConnection.observeReturningRoute()
    precondition(completed.watching && missedLoss, "lost replacement route before Done")

    let original = Route.selected!
    // A disconnect can reach Home after its bounded observation has ended.
    let late = Home()
    late.localConnection.rememberRoute()
    let early = await late.localConnection.observeReturningRoute()
    precondition(!early && late.localConnection.elapsed == 10000)
    let event = Notification(name: .init("vpn"), object: Home.NEVPNConnection(status: .disconnected))
    precondition(!late.receive(event))
    late.localConnection.status = .disconnected
    late.settings = true
    precondition(!late.receive(event))
    late.settings = false
    late.backgrounded = true
    precondition(!late.receive(event))
    late.backgrounded = false
    precondition(!late.receive(Notification(name: .init("vpn"))))
    precondition(late.receive(event) && !late.receive(event))
    precondition(late.localConnection.renewals == 0)
    // A successful foreground check supplies its own baseline without a scene transition.
    let checked = Home()
    checked.settings = true
    checked.recovery = .verification
    checked.phoneIssue = 1
    checked.verified()
    precondition(checked.phoneIssue == nil && !checked.watching)
    checked.localConnection.status = .disconnected
    precondition(!checked.receive(event))
    checked.settings = false
    precondition(!checked.receive(event))
    checked.recovery = .none
    precondition(checked.receive(event) && !checked.receive(event))
    precondition(checked.localConnection.renewals == 0)
    let unconfirmed = Home()
    unconfirmed.settings = true
    unconfirmed.localConnection.status = .disconnected
    unconfirmed.settings = false
    precondition(!unconfirmed.receive(event))
    let traced = Tunnel()
    var events = [String]()
    traced.routeDiagnostic = { events.append($0) }
    traced.rememberRoute()
    traced.tick = { _ in Route.selected = nil }
    let loss = await traced.observeReturningRoute()
    precondition(loss && events.first?.contains("saved=true") == true)
    precondition(events.contains { $0.contains("same=true") })
    precondition(events.contains { $0.contains("present=false") })
    precondition(events.contains("forget saved=true"))
    Route.selected = original
    // Regression from 17 Pro: interface removal lags the first active callback.
    for loss in [0, 100, 3000, 5000, 7000, 9999, 10001] {
        let monitor = Tunnel()
        Route.selected = original
        monitor.rememberRoute()
        monitor.tick = { if $0 >= loss { Route.selected = nil } }
        if loss == 0 { Route.selected = nil }
        let warned = await monitor.observeReturningRoute()
        precondition(warned == (loss <= 10000))
        precondition(monitor.elapsed <= 10000 && monitor.renewals == 0)
        Route.selected = nil
        monitor.status = .disconnected
        monitor.rememberRoute()
        precondition(monitor.returnedToDifferentRoute() == !warned)
        precondition(!monitor.returnedToDifferentRoute())
    }
    Route.selected = original
    let stopped = Tunnel()
    stopped.rememberRoute()
    stopped.tick = { _ in stopped.forgetRoute(); Route.selected = nil }
    let stale = await stopped.observeReturningRoute()
    precondition(!stale && stopped.elapsed == 250)
    stopped.tick = { _ in }
    Route.selected = original
    let background = Tunnel()
    background.rememberRoute()
    background.tick = { _ in withUnsafeCurrentTask { $0?.cancel() } }
    let cancelled = await Task { await background.observeReturningRoute() }.value
    precondition(!cancelled && background.elapsed == 250)
    background.status = .disconnected
    precondition(background.returnedToDifferentRoute())
    let t = Tunnel()
    let own = Route.current()!
    let other = Route.Route(index:2,address:123)
    t.rememberRoute()
    precondition(!t.returnedToDifferentRoute())
    t.rememberRoute()
    Route.selected = other
    precondition(t.returnedToDifferentRoute())
    precondition(!t.returnedToDifferentRoute())
    try await t.repairLocalRoute { true }
    Route.selected = own
    t.sharedRoute = own
    try await t.repairLocalRoute { true }
    t.sharedRoute = nil
    Route.active = [1,2]
    try await t.repairLocalRoute { true }
    Route.active = [1]
    Route.responds = true
    try await t.repairLocalRoute { true }
    Route.responds = false
    Route.onProbe = { Route.selected = other }
    try await t.repairLocalRoute { true }
    Route.selected = own
    var eligible = true
    Route.onProbe = { eligible = false }
    try await t.repairLocalRoute { eligible }
    Route.onProbe = nil
    t.cancelled = true
    try await t.repairLocalRoute { true }
    t.cancelled = false
    precondition(t.renewals == 0)
    try await t.repairLocalRoute { true }
    precondition(t.renewals == 1)
    precondition(HomeReconnect(check:.connection,routeChanged:true) == .routeChanged)
    precondition(HomeReconnect(check:nil,routeChanged:false) == .connection)
    for step in [PhoneCheck.firstFrame,.freshFrame] {
        precondition(HomeReconnect(check:step,routeChanged:false) == .screen)
    }
    for step in [PhoneCheck.touch,.controls] {
        precondition(HomeReconnect(check:step,routeChanged:false) == .touch)
    }
}
SWIFT
if [[ -n "${QA_SOURCE:-}" ]]; then cp "$tmp/check.swift" "$QA_SOURCE"; fi
echo '@main struct Main { static func main() async throws { try await exercise(); print("Home reconnect checks passed") } }' >> "$tmp/check.swift"
swiftc -parse-as-library -swift-version 6 "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"

# Only a fresh display from the most recent active interval counts.
echo 'import Foundation' > "$tmp/retry.swift"
sed -n '/^struct RetryFrameCheck {/,/^}/p' "$src/PhoneSetup.swift" >> "$tmp/retry.swift"
cat >> "$tmp/retry.swift" <<'SWIFT'
let t = Date()
var check = RetryFrameCheck()
let initial = check.revision
check.transition(active:false, now:t)
precondition(initial != check.revision)
precondition(!check.accepts(frame:t, ready:true))
check.transition(active:true, now:t)
precondition(!check.accepts(frame:nil, ready:true))
precondition(!check.accepts(frame:t, ready:true))
let next = t.addingTimeInterval(0.1)
precondition(!check.accepts(frame:next, ready:false))
precondition(check.accepts(frame:next, ready:true))
check.transition(active:false, now:next)
check.transition(active:true, now:t.addingTimeInterval(1))
precondition(!check.accepts(frame:next, ready:true))
SWIFT
swift "$tmp/retry.swift"
