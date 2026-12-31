#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
src=Examples/CellUseDemo
cat >"$tmp/test.swift" <<'SWIFT'
import Foundation
@MainActor final class Fixture {
    enum CellularStartup {
        enum Path {
            case wifi, cellular, offline, unknown
            @MainActor static var current = Self.offline
            @MainActor static func sample() async -> Self { await Task.yield(); return current }
        }
    }
    enum PreparationStep { case signing, download, checking }
    var preparationStep: PreparationStep?
    enum Step { case preparePhone }
    enum Event { case recovery(Step) }
    var journey: Fixture { self }
    var model: Fixture { self }
    enum Phase { case active, background }
    var phase = Phase.active, backgrounded = false
    var work: Task<Void,Never>?
    var restoreData = true, checkingPreparation = false
    var requests = 0, attempts = 0, issue = ""
    func record(_ event: Event) { requests += 1 }
    func find(_ phone: Int, prepareImage: Bool) async { precondition(prepareImage && phone == 7); attempts += 1 }
    func tap() {
        let phone = 7
SWIFT
sed -n '/^                primary(offeringPreparation /,/^                }$/ { /^                primary(/d; /^                }$/d; p; }' "$src/PhoneSetup.swift" >>"$tmp/test.swift"
cat >>"$tmp/test.swift" <<'SWIFT'
    }
}
@main struct Test {
    @MainActor static func main() async {
        let f = Fixture()
        f.tap()
        await f.work?.value
        guard f.requests == 0, f.attempts == 0, f.restoreData, !f.checkingPreparation else {
            print("FAIL offline preparation dispatched"); exit(1)
        }
        for network in [Fixture.CellularStartup.Path.wifi, .cellular] {
            Fixture.CellularStartup.Path.current = network
            let g = Fixture()
            g.tap()
            g.tap()
            await g.work?.value
            precondition(g.requests == 1 && g.attempts == 1 && !g.restoreData)
        }
        // A previous preparation can clear restoreData before losing the network.
        for step in [Fixture.PreparationStep.signing, .download] {
            let g = Fixture()
            Fixture.CellularStartup.Path.current = .cellular
            g.tap()
            await g.work?.value
            precondition(!g.restoreData && g.attempts == 1)
            g.preparationStep = step
            Fixture.CellularStartup.Path.current = .offline
            g.tap()
            await g.work?.value
            guard g.attempts == 1, g.requests == 1, g.issue.contains("internet"), !g.checkingPreparation else {
                print("FAIL offline retry dispatched after", step); exit(1)
            }
            Fixture.CellularStartup.Path.current = .wifi
            g.tap()
            await g.work?.value
            precondition(g.attempts == 2 && g.requests == 2)
        }
        let local = Fixture()
        local.restoreData = false
        local.preparationStep = .checking
        Fixture.CellularStartup.Path.current = .offline
        local.tap()
        await local.work?.value
        precondition(local.attempts == 1)
        let unknown = Fixture()
        unknown.restoreData = false
        unknown.preparationStep = .signing
        Fixture.CellularStartup.Path.current = .unknown
        unknown.tap()
        await unknown.work?.value
        precondition(unknown.attempts == 1)
        let cancelled = Fixture()
        cancelled.tap()
        cancelled.work?.cancel()
        await cancelled.work?.value
        precondition(cancelled.attempts == 0 && !cancelled.checkingPreparation)
        let away = Fixture()
        away.tap()
        away.backgrounded = true
        await away.work?.value
        precondition(away.attempts == 0 && !away.checkingPreparation)
        print("Offline preparation checks passed")
    }
}
SWIFT
swiftc -parse-as-library -swift-version 6 "$tmp/test.swift" -o "$tmp/test"
"$tmp/test"
