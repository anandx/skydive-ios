#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CARGO_TARGET_DIR="$PWD/.build/cellular-restart-tests"
export RUSTC="$(rustup which rustc --toolchain 1.95.0)"
rustup run 1.95.0 cargo run --locked --manifest-path Tests/CellularRestart/Cargo.toml

# Exercise the actual eligibility predicate with controlled route/lifecycle inputs.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
final class Fixture {
    enum State { case active, inactive, connected, disconnected }
    var UIApplication = App()
    struct App {
        var shared: App { self }
        var applicationState = State.active
        var isProtectedDataAvailable = true
    }
    struct Evidence { var generation = UUID(); var ended = false }
    var evidence = Evidence()
    var cellularGeneration: UUID?
    var cellularRoute = 0, manualStartGeneration = 0
    var closing = false, backgrounded = false, usingExistingRoute = false
    var session: Int? = 1
    var cellularPhone: String?
    var status = State.connected
    var localConnection: Self { self }
    var UserDefaults: Self { self }
    var standard: Self { self }
    func string(forKey: String) -> String? { "saved" }
SWIFT
sed -n '/^    func allowCellularRestart()/,/^    func parkCellularLink()/p' Examples/CellUseDemo/ProbeModel.swift | sed '$d' >> "$tmp/main.swift"
cat >> "$tmp/main.swift" <<'SWIFT'
    static func verify() {
        let f = Fixture()
        precondition(!f.canReuseCellularLink)
        f.allowCellularRestart()
        precondition(f.canReuseCellularLink)
        let invalidations: [(inout Fixture) -> Void] = [
            { $0.backgrounded = true }, { $0.closing = true },
            { $0.UIApplication.applicationState = .inactive },
            { $0.UIApplication.isProtectedDataAvailable = false },
            { $0.status = .disconnected }, { $0.usingExistingRoute = true },
            { $0.manualStartGeneration += 1 }, { $0.session = nil },
            { $0.cellularPhone = "changed" }, { $0.evidence.ended = true },
            { $0.evidence.generation = UUID() }
        ]
        for invalidate in invalidations {
            var copy = Fixture()
            copy.allowCellularRestart()
            invalidate(&copy)
            precondition(!copy.canReuseCellularLink)
        }
        print("PASS: eligibility, lifecycle, lock, route, phone and session invalidation")
    }
}
Fixture.verify()
SWIFT
swiftc -swift-version 6 "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
