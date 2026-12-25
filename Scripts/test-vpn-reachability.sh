#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Keep the actual retry and model logic. Replace network I/O and the iOS
# controller only in this throwaway fixture, never in the app target.
cat > "$tmp/check.swift" <<'SWIFT'
import Foundation
import Observation
actor Network {
    static let shared = Network()
    private var replies: [ChatGPTReachability.Result] = []
    func load(_ values: [ChatGPTReachability.Result]) { replies = values }
    func probe() -> ChatGPTReachability.Result {
        precondition(!replies.isEmpty)
        return replies.removeFirst()
    }
}
SWIFT
sed -n '/^enum ChatGPTReachability/,$p' Examples/CellUseDemo/SessionConnection.swift |
  sed '/^    static func check() async -> Result {/,/^    }$/c\
    static func check() async -> Result { await Network.shared.probe() }
' >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
@MainActor enum SkyPhoneAnalytics {
    static var count = 0
    static func vpnChoice(_ outcome: String, source: String) {}
    static func vpnReachability(before: ChatGPTReachability.Result, after: ChatGPTReachability.Result, recheck: Bool) {
        count += 1
    }
}
@MainActor final class Controller {
    enum Status { case connected, disconnected }
    var status = Status.disconnected
    var manualStartGeneration: UInt64 = 0
    var usingExistingRoute = false
    var instant = false
    var stops = 0
    func disconnect() { stops += 1; status = .disconnected }
    func connect(displayName: String, confirmSwitch: @MainActor () async -> Bool) async throws {
        if !instant { try await Task.sleep(for:.milliseconds(50)) }
        guard await confirmSwitch() else { throw CancellationError() }
        if status != .connected && !usingExistingRoute { manualStartGeneration += 1 }
        status = .connected
    }
}
SWIFT
sed -n '/^@MainActor @Observable/,/^}$/p' Examples/CellUseDemo/VPNChoice.swift >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
@MainActor @Observable final class ProbeModel {
    let localConnection = Controller()
SWIFT
sed -n '/^    private(set) var possibleVPNConflict/,/^    func clearVPNWarning()/p' Examples/CellUseDemo/ProbeModel.swift >> "$tmp/check.swift"
sed -n '/^    func clearVPNWarning()/,/^    }$/p' Examples/CellUseDemo/ProbeModel.swift | tail -n +2 >> "$tmp/check.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
    func settle() async { await connectivityCheck?.value }
}
@main struct Main {
    @MainActor static func waitForPrompt(_ choice: VPNChoice) async throws {
        for _ in 0..<300 where !choice.presented { try await Task.sleep(for:.milliseconds(10)) }
        precondition(choice.presented)
    }

    @MainActor static func main() async throws {
        let net = Network.shared
        let model = ProbeModel()
        await net.load([.reachable, .unreachable, .unreachable])
        let choice = VPNChoice(.setup)
        for allow in [false, true] {
            let consent = Task { await choice.confirm() }
            try await waitForPrompt(choice)
            precondition(choice.recovery == nil)
            choice.resolve(allow ? .proceed : .cancel)
            let accepted = await consent.value
            precondition(accepted == allow && !choice.presented)
        }
        let setup = Task {
            try await model.connectLocalVPN(confirmSwitch: { true }, onConflict: choice.recover)
        }
        try await waitForPrompt(choice)
        precondition(choice.recovery?.model === model && model.possibleVPNConflict && model.chatGPTUnreachable)
        await net.load([.unknown])
        model.checkVPNReachability()
        await model.settle()
        precondition(model.possibleVPNConflict && model.chatGPTUnreachable)
        await net.load([.reachable])
        model.checkVPNReachability()
        await model.settle()
        precondition(!model.chatGPTUnreachable && !model.possibleVPNConflict)

        precondition(choice.presented)
        choice.resolve(.proceed)
        try await setup.value
        precondition(!choice.presented && model.localConnection.stops == 0)

        for scenario in ["disconnect", "background", "cancel", "stale", "external", "override"] {
            let saved = ProbeModel()
            let prompt = VPNChoice(.session)
            await net.load([.reachable, .unreachable, .unreachable])
            let start = Task {
                try await saved.connectLocalVPN(confirmSwitch: { true }, onConflict: prompt.recover)
            }
            try await waitForPrompt(prompt)
            switch scenario {
            case "cancel": start.cancel()
            case "background": prompt.resolve(.cancel)
            case "override": prompt.resolve(.proceed)
            default:
                if scenario == "stale" { saved.localConnection.manualStartGeneration += 1 }
                if scenario == "external" { saved.localConnection.usingExistingRoute = true }
                prompt.resolve(.disconnect)
                prompt.resolve(.proceed)
            }
            do {
                try await start.value
                precondition(scenario == "override")
            } catch is CancellationError {
                precondition(scenario != "override")
            }
            precondition(!prompt.presented && prompt.recovery == nil)
            precondition(saved.localConnection.stops == (scenario == "disconnect" ? 1 : 0))
            if scenario == "disconnect" { precondition(!saved.chatGPTUnreachable) }
            if scenario == "background" {
                try await saved.connectLocalVPN(confirmSwitch: { true }, onConflict: { _ in fatalError("reuse") })
            }
        }

        let transient = ProbeModel()
        await net.load([.reachable, .unreachable, .reachable])
        try await transient.connectLocalVPN(confirmSwitch: { true }, onConflict: { _ in fatalError("transient") })
        precondition(!transient.checkingVPN && !transient.possibleVPNConflict)

        let immediate = ProbeModel()
        immediate.localConnection.instant = true
        await net.load([.unreachable, .unreachable])
        try await immediate.connectLocalVPN(confirmSwitch: { true }, onConflict: { _ in fatalError("no baseline") })
        await immediate.settle()
        precondition(immediate.chatGPTUnreachable && !immediate.possibleVPNConflict)
        await net.load([.unreachable, .reachable])
        immediate.checkVPNReachability()
        await immediate.settle()
        precondition(!immediate.chatGPTUnreachable)
        await net.load([.unknown])
        immediate.checkVPNReachability()
        await immediate.settle()
        precondition(!immediate.chatGPTUnreachable)

        let count = SkyPhoneAnalytics.count
        try await immediate.connectLocalVPN(confirmSwitch: { true }, onConflict: { _ in fatalError("no baseline") })
        await immediate.settle()
        let reused = ProbeModel()
        reused.localConnection.usingExistingRoute = true
        await net.load([.reachable])
        try await reused.connectLocalVPN(confirmSwitch: { true }, onConflict: { _ in fatalError("external") })
        await reused.settle()
        precondition(!reused.chatGPTUnreachable && !reused.checkingVPN)
        await net.load([.unreachable,.unreachable])
        immediate.checkVPNReachability()
        try await Task.sleep(for:.milliseconds(50))
        immediate.clearVPNWarning()
        await immediate.settle()
        precondition(!immediate.chatGPTUnreachable && !immediate.checkingVPN)
        await net.load([.unreachable,.unreachable])
        immediate.checkVPNReachability()
        immediate.localConnection.manualStartGeneration += 1
        await immediate.settle()
        precondition(!immediate.chatGPTUnreachable && !immediate.checkingVPN)
        precondition(SkyPhoneAnalytics.count == count)
        print("VPN reachability, retry, recovery, cancellation, reuse and stale route checks passed")
    }
}
SWIFT
swiftc -swift-version 6 -parse-as-library "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"
