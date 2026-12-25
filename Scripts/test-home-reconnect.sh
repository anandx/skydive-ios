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
    func renewStalledRoute(until: ContinuousClock.Instant, eligible: @MainActor () -> Bool) async throws -> Bool {
        precondition(eligible())
        renewals += 1
        return true
    }
SWIFT
sed -n '/^    private var previousRoute:/,/^    \/\/\/ Saves the profile/p' Sources/CellUseTunnel/CellUseTunnelController.swift >> "$tmp/check.swift"
echo '}' >> "$tmp/check.swift"
sed -n '/^enum HomeReconnect:/,/^}/p; /^enum PhoneCheck:/,/^}/p' Examples/CellUseDemo/GlideReconnect.swift >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
@MainActor func exercise() async throws {
    typealias Route = ExistingLocalRoute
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
