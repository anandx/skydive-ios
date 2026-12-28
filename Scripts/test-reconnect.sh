#!/bin/bash
set -eu
# Starting a display stream has coincided with system-wide mic silence.
# Require explicit screenshots at every app-side client construction site.
calls=$(grep -h 'NativeSessionClient.deviceHubLive(' Examples/CellUseDemo/*.swift)
test -n "$calls"
if echo "$calls" | grep -vF 'NativeSessionClient.deviceHubLive(probeScreenshots: true)'; then
    echo "Unexpected screen transport" >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Compile the production coordinator against a deterministic phone and tunnel.
grep -A1 'case .developerImageUnavailable, .developerImageIncompatible:' Examples/CellUseDemo/GlideHome.swift | grep -qF 'Settings → Phone control → Reconnect → Prepare iPhone'
sed -e '/func waitForPhone/,$s/Task.sleep(for: min(.*$/ContinuousClock.poll()/' -e '/^import DeviceHub/d' -e '/^import NetworkExtension/d' -e 's/UserDefaults.standard/MockDefaults.shared/g' Examples/CellUseDemo/GlideReconnect.swift > "$tmp/reconnect.swift"
cat > "$tmp/test.swift" <<'SWIFT'
import Foundation
// Replace only time and polling in waitForPhone. Keep its production budgets.
@MainActor enum ContinuousClock {
    typealias Instant = _Concurrency.ContinuousClock.Instant
    static var now = _Concurrency.ContinuousClock.now
    static var pause = false
    static var interval: Duration = .seconds(1)
    static var tick: (() -> Void)?
    static func poll() async throws {
        try Task.checkCancellation()
        now = now.advanced(by:interval)
        tick?()
        if pause { try await Task.sleep(for: .seconds(5)) }
        await Task.yield()
    }
}
@MainActor var owner: UInt64 = 0
@MainActor var armed = false
@MainActor var armCount = 0
@MainActor var clearedRequests = 0
@MainActor func skyphone_prepare_ddi(_ id: UnsafePointer<CChar>?) -> UInt64 {
    guard owner == 0 else { return 0 }
    precondition(id.map { String(cString:$0) } == "two")
    owner = UInt64(clearedRequests + 1)
    return owner
}
@MainActor func skyphone_arm_ddi(_ token: UInt64) -> Bool {
    precondition(token != 0 && token == owner && !armed)
    armCount += 1
    armed = true
    return true
}
@MainActor var downloads: [String] = []
typealias Properties = [String:Any]
@MainActor final class MixpanelInstance {
    var optedOut = false, flushed = 0
    var events: [Properties] = []
    func hasOptedOutTracking() -> Bool { optedOut }
    func track(event: String, properties: Properties) {
        precondition(event == "Phone Check Result")
        events.append(properties)
    }
    func flush() { flushed += 1 }
}
struct MixpanelOptions {
    let token:String, flushInterval:Int, trackAutomaticEvents:Bool, useUniqueDistinctId:Bool, serverURL:String
}
@MainActor enum Mixpanel {
    static let instance = MixpanelInstance()
    static func initialize(options: MixpanelOptions) -> MixpanelInstance { instance }
}
@MainActor enum SkyPhoneAnalytics {
    static var client: MixpanelInstance?
    static let runtime = "test", token = "", region = "US", servers = ["US":""]
    static var isConfigured = true
SWIFT
sed -n '/^    static func phoneCheck(/,/^    }/p; /^    private static func send(name:/,/^    }/p' Examples/CellUseDemo/SkyPhoneAnalytics.swift >> "$tmp/test.swift"
cat >> "$tmp/test.swift" <<'SWIFT'
    static var outcomes: [String] = []
    static var onDisconnect: (() -> Void)?
    static func discovery(_ outcome: String, restarted: Bool) {
        outcomes.append(outcome)
        if outcome == "vpnDisconnected" { onDisconnect?() }
    }
    static var failures: [DDIDownloadFailure] = []
    static func downloadFailed(_ failure: DDIDownloadFailure) { failures.append(failure) }
}
@MainActor func skyphone_ddi_failure(_ token: UInt64, _ out: UnsafeMutablePointer<UInt8>?, _ capacity: Int) -> Int {
    precondition(token == owner && armed)
    guard !downloads.isEmpty else { return 0 }
    let bytes = Array(downloads.removeFirst().utf8)
    precondition(bytes.count <= capacity)
    for (i, byte) in bytes.enumerated() { out![i] = byte }
    return bytes.count
}
@MainActor func skyphone_ddi_stage(_ token: UInt64) -> UInt8 {
    precondition(token != 0 && token == owner)
    return armed ? 5 : 1
}
@MainActor func skyphone_finish_ddi(_ token: UInt64) {
    precondition(token != 0 && token == owner)
    owner = 0
    armed = false
    clearedRequests += 1
}
@MainActor final class MockDefaults {
    static let shared = MockDefaults()
    var values = [String:Any]()
    func string(forKey key:String) -> String? { values[key] as? String }
    func set(_ value:Any,forKey key:String) { values[key] = value }
}
struct DeviceSummary {
    struct ID: Equatable { let rawValue:String }
    enum State { case reachable, unavailable }
    let id:ID
    var reachability:State = .reachable
}
struct Frame {
    struct Metadata {
        enum Orientation { case portrait, landscape }
        var receivedAt = Date()
        var orientation = Orientation.portrait
    }
    var metadata = Metadata()
}
@MainActor final class Tunnel {
    enum Status { case connected, disconnected, connecting, invalid }
    var status = Status.connected
    var calls = 0
    var recover: (() -> Void)?
    var recoveries = 0
    var usingExistingRoute = false
    var renewal: (() -> Void)?
    var renewals = 0
    func renewStalledRoute(until deadline:ContinuousClock.Instant, eligible: @MainActor () -> Bool) async throws -> Bool {
        precondition(!usingExistingRoute)
        guard let renewal, eligible(), ContinuousClock.now < deadline else { return false }
        renewals += 1
        renewal()
        return true
    }
    var onReload: (() -> Void)?
    func recoverInterruptedStart(eligible: @MainActor () -> Bool) async throws -> Bool {
        recoveries += 1
        guard eligible() else { return false }
        await Task.yield()
        onReload?()
        guard eligible() else { return false }
        guard let recover else { return false }
        recover()
        return true
    }
    func connect(displayName:String) async throws { calls += 1 }
}
@MainActor final class ProbeModel {
    struct Agent { var active = false }
    var agentRun:Agent?
    var latestFrame:Frame?
    var hasSession = false, pairing = false, connecting = false, closing = false
    var initialized = false, backgrounded = false, canStart = true, discoveryActive = false
    var inputReady = true, layoutReady = true
    var phoneReady:Bool { hasSession && latestFrame != nil && inputReady && layoutReady }
    let localConnection = Tunnel()
    func connectLocalVPN(confirmSwitch: @MainActor () async -> Bool, onConflict: (@MainActor (ProbeModel) async -> Bool)? = nil) async throws { try await localConnection.connect(displayName:"SkyPhone") }
    var devices = [DeviceSummary(id:.init(rawValue:"one"))]
    var opened:String?
    enum Failure { case peerAuthenticationFailed, pairingRejected, secureConnectionFailed }
    var lastFailure: Failure?
    var fail = false, stall = false
    var openedAt: _Concurrency.ContinuousClock.Instant?
    var frameOrientation = Frame.Metadata.Orientation.portrait
    var stops = 0, restarts = 0, discoverySnapshots = 0, connects = 0
    var publishSnapshot = true, rejectOnRestart = false, disconnectOnRestart = false
    var immediateResult: String?
    var verificationResult: (Int, String)?
    func verification(for id: String) async -> (Int, String)? { verificationResult }
    func restartPhoneDiscovery() async throws {
        restarts += 1
        startDiscovery()
        if publishSnapshot { discoverySnapshots += 1 }
        if let immediateResult { verificationResult = (10, immediateResult) }
        if rejectOnRestart { verificationResult = (7, "rejected") }
        if denyOnRestart { denied = true }
        if disconnectOnRestart { localConnection.status = .disconnected }
    }
    var denyOnRestart = false
    final class Probe { var denied = false; func stop() {} }
    let probe = Probe()
    var denied: Bool { get { probe.denied } set { probe.denied = newValue } }
    func phoneNetworkProbe() -> Probe { probe }

    func stop() async { stops += 1; discoveryActive = false; hasSession = false; latestFrame = nil }
    func prepare() async { initialized = true }
    func startDiscovery() { discoveryActive = true }
    func connect(to device:DeviceSummary) {
        connects += 1
        lastFailure = nil
        opened = device.id.rawValue
        openedAt = ContinuousClock.now
        if stall { connecting = true; return }
        if !fail { hasSession = true; latestFrame = Frame(metadata: .init(orientation: frameOrientation)) }
    }
}
enum DeviceHubError { case developerImageUnavailable, developerImageIncompatible, developerModeDisabled, peerAuthenticationFailed }
SWIFT
sed -n '/^@MainActor private func firstScreenVPNHint/,/^}/p' Examples/CellUseDemo/PhoneSetup.swift >> "$tmp/test.swift"
sed -n '/^@MainActor private func phoneTimeoutGuidance/,/^}/p' Examples/CellUseDemo/PhoneSetup.swift >> "$tmp/test.swift"
cat >> "$tmp/test.swift" <<'SWIFT'
@main struct Test {
    @MainActor static func main() async throws {
        let timeout = ProbeModel()
        for status in [Tunnel.Status.connected, .disconnected, .connecting, .invalid] {
            timeout.localConnection.status = status
            for (shared, closing) in [(false,false), (true,false), (false,true), (true,true)] {
                timeout.localConnection.usingExistingRoute = shared
                timeout.closing = closing
                for gate in [PhoneCheck.connection, .firstFrame, .freshFrame, .touch, .controls] {
                    let message = firstScreenVPNHint(gate, model:timeout)
                    for away in [true,false] {
                        timeout.backgrounded = away
                        let hint = phoneTimeoutGuidance(gate, model:timeout)
                        if let message { precondition(hint == message) }
                        else if away && gate != .connection && gate != .discovery {
                            precondition(hint.contains("keep SkyPhone open") && !hint.contains("restart"))
                        } else { precondition(hint == gate.rawValue + " timed out. " + gate.recovery) }
                    }
                    if status == .disconnected && gate == .firstFrame && !shared && !closing {
                        precondition(message == "SkyPhone’s VPN is disconnected. Tap Try again to reconnect.")
                    } else {
                        precondition(message == nil)
                    }
                }
            }
        }
        precondition(offersPhonePreparation(.developerImageUnavailable))
        precondition(offersPhonePreparation(.developerImageIncompatible))
        precondition(!offersPhonePreparation(.developerModeDisabled))
        precondition(!offersPhonePreparation(.peerAuthenticationFailed))
        precondition(!offersPhonePreparation(nil))
        let stalled = ProbeModel()
        stalled.discoveryActive = true
        stalled.devices[0].reachability = .unavailable
        let target = stalled.devices[0]
        let began = ContinuousClock.now
        stalled.stall = true
        stalled.verificationResult = (1, "rejected") // old evidence must not fail a fresh attempt
        ContinuousClock.tick = {
            if began.duration(to: ContinuousClock.now) == .seconds(4) {
                stalled.devices[0].reachability = .reachable
            }
        }
        do { try await stalled.waitForPhone(target); fatalError() } catch GlideReconnectError.unavailable {}
        precondition(stalled.restarts == 1 && stalled.opened == "one")
        precondition(stalled.openedAt!.duration(to:ContinuousClock.now) == .seconds(6))
        precondition(SkyPhoneAnalytics.outcomes == ["restart", "rediscovered"])
        let sink = Mixpanel.instance
        precondition(sink.events.count == 1 && sink.events[0]["outcome"] as? String == "timeout")
        precondition(sink.events[0]["discovery_ms"] as? Int == 4000 && sink.events[0]["total_ms"] as? Int == 10000)
        let rejected = ProbeModel()
        rejected.discoveryActive = true
        rejected.devices[0].reachability = .unavailable
        ContinuousClock.tick = { rejected.verificationResult = (2, "rejected") }
        do { try await rejected.waitForPhone(target); fatalError() } catch DiscoveryIssue.verificationRejected {}
        precondition(rejected.restarts == 0 && rejected.opened == nil)
        ContinuousClock.tick = nil
        precondition(sink.events.last?["outcome"] as? String == "rejection")
        precondition(sink.events.last?["total_ms"] as? Int == 1000)
        let all = ProbeModel()
        all.devices[0].reachability = .unavailable
        all.discoveryActive = true
        all.stall = true
        let origin = ContinuousClock.now
        ContinuousClock.tick = {
            switch origin.duration(to:ContinuousClock.now).components.seconds {
            case 1: all.devices[0].reachability = .reachable
            case 2: all.hasSession = true
            case 3: all.latestFrame = Frame(metadata:.init(receivedAt:.distantPast))
            case 4: all.latestFrame = Frame(); all.inputReady = false
            case 5: all.inputReady = true; all.layoutReady = false
            case 6: all.layoutReady = true
            default: fatalError()
            }
        }
        try await all.waitForPhone(target)
        ContinuousClock.tick = nil
        let result = sink.events.last!
        precondition(result.count == 10 && result["outcome"] as? String == "success")
        precondition(result["total_ms"] as? Int == 6000 && result["last_stage"] as? String == "controls")
        for key in ["discovery_ms","connection_ms","first_frame_ms","fresh_frame_ms","touch_ms","layout_controls_ms"] {
            precondition(result[key] as? Int == 1000)
        }
        precondition(sink.flushed == 3)
        sink.optedOut = true
        rejected.denied = true
        do { try await rejected.waitForPhone(target); fatalError() } catch DiscoveryIssue.localNetworkDenied {}
        precondition(sink.events.count == 3 && sink.flushed == 3 && sink.optedOut)
        sink.optedOut = false
        rejected.denied = false
        rejected.localConnection.status = .disconnected
        do { try await rejected.waitForPhone(target); fatalError() } catch DiscoveryIssue.vpnDisconnected {}
        // Time spent waiting for a frame or controls shares the same deadline.
        for gate in [PhoneCheck.firstFrame, .freshFrame, .touch, .controls] {
            let pending = ProbeModel()
            pending.discoveryActive = true
            pending.stall = true
            let started = ContinuousClock.now
            ContinuousClock.tick = {
                pending.hasSession = true
                if gate != .firstFrame { pending.latestFrame = Frame() }
                if gate == .freshFrame { pending.latestFrame?.metadata.receivedAt = .distantPast }
                pending.inputReady = gate != .touch
                pending.layoutReady = gate != .controls
            }
            do { try await pending.waitForPhone(target); fatalError() } catch GlideReconnectError.unavailable {}
            precondition(started.duration(to: ContinuousClock.now) == .seconds(10))
            precondition(sink.events.last?["last_stage"] as? String == String(describing:gate))
            precondition(sink.events.last?["outcome"] as? String == "timeout")
        }
        ContinuousClock.tick = nil
        let recovered = ProbeModel()
        recovered.discoveryActive = false
        recovered.devices[0].reachability = .unavailable
        ContinuousClock.tick = { if recovered.restarts == 1 { recovered.devices[0].reachability = .reachable } }
        try await recovered.waitForPhone(target)
        precondition(recovered.readyToStream && recovered.restarts == 1)
        ContinuousClock.tick = nil
        MockDefaults.shared.values = [:]
        let probe = ProbeModel()
        precondition(probe.pendingPhoneCheck == .connection)
        probe.hasSession = true
        precondition(probe.pendingPhoneCheck == .firstFrame)
        probe.latestFrame = Frame(metadata:.init(receivedAt:Date(timeIntervalSinceNow:-3)))
        precondition(probe.pendingPhoneCheck == .freshFrame)
        probe.latestFrame = Frame()
        probe.inputReady = false
        precondition(probe.pendingPhoneCheck == .touch)
        probe.inputReady = true
        probe.layoutReady = false
        precondition(probe.pendingPhoneCheck == .controls)
        probe.layoutReady = true
        precondition(probe.pendingPhoneCheck == nil)
        let model = ProbeModel()
        try await model.restorePhone()
        precondition(model.opened == "one" && model.readyToStream)
        try await model.restorePhone()
        precondition(model.localConnection.calls == 1)
        model.latestFrame = nil
        Task { @MainActor in model.latestFrame = Frame() }
        try await model.restorePhone()
        precondition(model.localConnection.calls == 1)
        model.latestFrame?.metadata.receivedAt = .distantPast
        model.devices.insert(.init(id:.init(rawValue:"two")),at:0)
        try await model.restorePhone()
        precondition(model.localConnection.calls == 2 && model.opened == "one")
        await model.stop()
        model.opened = nil
        model.devices.removeLast()
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.choose {}
        precondition(model.opened == nil)
        MockDefaults.shared.values = [:]
        model.devices.append(.init(id:.init(rawValue:"three")))
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.choose {}
        model.devices.removeLast()
        model.devices[0].reachability = .unavailable
        ContinuousClock.tick = { withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { try await model.restorePhone() }
        do { try await task.value; fatalError() } catch is CancellationError {}
        precondition(model.opened == nil)
        // A different reachable phone cannot extend discovery or receive consent.
        let unavailable = model.devices[0]
        model.devices.append(.init(id:.init(rawValue:"other")))
        let before = sink.events.count
        for preparing in [false, true] {
            let start = ContinuousClock.now
            ContinuousClock.tick = { precondition(!armed) }
            var discoverySteps: [PreparationStep] = []
            do {
                try await model.waitForPhone(unavailable, preparingImage:preparing, progress:{ discoverySteps.append($0) })
                fatalError("Unreachable phone reported ready")
            } catch DiscoveryIssue.noResponse {}
            precondition(discoverySteps == (preparing ? [.connecting] : []))
            precondition(start.duration(to:ContinuousClock.now) == .seconds(preparing ? 25 : 5))
            precondition(model.opened == nil && owner == 0)
        }
        precondition(sink.events.count == before + 1 && sink.events.last?["total_ms"] as? Int == 5000)
        precondition(clearedRequests == 1)
        model.devices.removeLast()
        // A phone discovered at second 24 gets its entire preparation window.
        let start = ContinuousClock.now
        model.stall = true
        downloads = [
            #"{"file":"BuildManifest.plist","mirror":"raw.githubusercontent.com","attempt":1,"duration_ms":80,"error":"http","http_status":429}"#,
            #"{"file":"BuildManifest.plist","mirror":"cdn.jsdelivr.net","attempt":2,"duration_ms":6001,"error":"timeout","http_status":null}"#
        ]
        ContinuousClock.tick = {
            if start.duration(to:ContinuousClock.now) == .seconds(24) {
                precondition(!armed)
                model.devices[0].reachability = .reachable
            }
        }
        do {
            try await model.waitForPhone(unavailable, preparingImage:true)
            fatalError("Stalled preparation reported ready")
        } catch GlideReconnectError.unavailable {}
        precondition(model.opened == "two" && start.duration(to:model.openedAt!) == .seconds(24))
        precondition(model.openedAt!.duration(to:ContinuousClock.now) == .seconds(270))
        precondition(owner == 0 && clearedRequests == 2)
        let failures = SkyPhoneAnalytics.failures
        precondition(failures.count == 2 && failures[0].http_status == 429 && failures[1].http_status == nil)
        precondition(failures[0].file == "BuildManifest.plist" && failures[1].mirror == "cdn.jsdelivr.net")
        precondition(failures[1].duration_ms == 6001 && failures[1].error == "timeout" && failures[1].attempt == 2)
        ContinuousClock.tick = nil
        model.connecting = false
        let ordinary = ContinuousClock.now
        var checks: [PhoneCheck] = []
        do { try await model.waitForPhone(model.devices[0], check:{ checks.append($0) }); fatalError() }
        catch GlideReconnectError.unavailable {}
        precondition(checks == [.discovery, .connection])
        precondition(ordinary.duration(to:ContinuousClock.now) == .seconds(10))
        model.connecting = false
        model.opened = nil
        ContinuousClock.pause = true
        let first = Task { try await model.waitForPhone(model.devices[0], preparingImage:true) }
        for _ in 0..<1000 where !armed { await Task.yield() }
        precondition(armed)
        let original = owner
        let second = ProbeModel()
        do { try await second.waitForPhone(second.devices[0], preparingImage:true); fatalError() }
        catch GlideReconnectError.busy {}
        precondition(original != 0 && owner == original && armed && second.opened == nil)
        first.cancel()
        ContinuousClock.pause = false
        do { try await first.value; fatalError() } catch is CancellationError {}
        precondition(owner == 0 && !armed && clearedRequests == 3)
        model.connecting = false
        model.stall = false
        model.fail = true
        var steps: [PreparationStep] = []
        do {
            try await model.waitForPhone(model.devices[0], preparingImage:true, progress:{ steps.append($0) })
            fatalError("Failed preparation reported ready")
        } catch GlideReconnectError.unavailable {}
        precondition(steps == [.connecting, .signing])
        precondition(steps[1].recovery.contains("Apple"))
        precondition(owner == 0 && clearedRequests == 4)
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.unavailable {}
        model.fail = false
        try await model.waitForPhone(model.devices[0], preparingImage:true)
        precondition(model.readyToStream && owner == 0 && !armed && clearedRequests == 5)
        await model.stop()
        MockDefaults.shared.values = [:]
        model.devices = []
        do { try await model.restorePhone(); fatalError() } catch GlideReconnectError.pairing {}
        let idle = ProbeModel()
        idle.initialized = true
        idle.discoveryActive = false
        try await idle.restorePhone()
        precondition(idle.stops == 0 && idle.readyToStream)
        await idle.stop()
        try await idle.restorePhone()
        precondition(idle.readyToStream && idle.opened == "one")
        let landscape = ProbeModel()
        landscape.frameOrientation = .landscape
        try await landscape.restorePhone()
        precondition(landscape.readyToStream && landscape.latestFrame?.metadata.orientation == .landscape)
        landscape.latestFrame?.metadata.receivedAt = .distantPast
        precondition(!landscape.readyToStream)
        try await landscape.restorePhone()
        precondition(landscape.readyToStream && landscape.latestFrame?.metadata.orientation == .landscape)
        precondition(owner == 0 && clearedRequests == 5)
        // A transient Prepare verification failure may refresh discovery only
        // before consent is armed. Simulate a stale reachable row throughout.
        for mode in ["transport","timeout","unreachable","failed","rejected","repeat","cancel",
                     "lostVPN","denied","denyAfter","lostDuring","denyDuring","lateReject","noSnapshot","noSuccess","differentPhone","postArm"] {
            let phone = ProbeModel()
            phone.devices = [unavailable]
            phone.publishSnapshot = mode != "noSnapshot"
            phone.disconnectOnRestart = mode == "lostVPN"
            phone.denied = mode == "denied"
            phone.denyOnRestart = mode == "denyAfter"
            phone.fail = mode == "postArm"
            phone.immediateResult = switch mode {
            case "repeat": "transport"
            case "lateReject": "rejected"
            case "noSuccess": nil
            default: "succeeded"
            }
            let start = ContinuousClock.now
            let arms = armCount
            let releases = clearedRequests
            ContinuousClock.tick = {
                let seconds = start.duration(to:ContinuousClock.now).components.seconds
                if start.duration(to:ContinuousClock.now) == .seconds(1) {
                    let status = ["timeout","unreachable","failed","rejected"].contains(mode) ? mode : "transport"
                    phone.verificationResult = (1,status)
                    phone.devices[0].reachability = .reachable
                    if mode == "differentPhone" { phone.devices = [target] }
                }
                if seconds == 1 && mode.hasSuffix("During") {
                    ContinuousClock.interval = .milliseconds(400)
                }
                if start.duration(to:ContinuousClock.now) == .milliseconds(1400) && mode == "lostDuring" { phone.localConnection.status = .disconnected }
                if start.duration(to:ContinuousClock.now) == .milliseconds(1400) && mode == "denyDuring" { phone.denied = true }
                if seconds == 2 && mode == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
            }
            let run = Task { try await phone.waitForPhone(unavailable, preparingImage:true) }
            let pass = ["transport","timeout","unreachable"].contains(mode)
            do {
                try await run.value
                precondition(pass && phone.opened == "two")
            } catch DiscoveryIssue.verificationRejected { precondition(["rejected","lateReject"].contains(mode)) }
              catch DiscoveryIssue.verificationFailed { precondition(["failed","repeat","noSuccess"].contains(mode)) }
              catch DiscoveryIssue.vpnDisconnected { precondition(["lostVPN","lostDuring"].contains(mode)) }
              catch DiscoveryIssue.localNetworkDenied { precondition(["denied","denyDuring","denyAfter"].contains(mode)) }
              catch DiscoveryIssue.noResponse { precondition(["differentPhone","noSnapshot"].contains(mode)) }
              catch GlideReconnectError.unavailable { precondition(mode == "postArm") }
              catch is CancellationError { precondition(mode == "cancel") }
            ContinuousClock.tick = nil
            ContinuousClock.interval = .seconds(1)
            precondition(owner == 0 && !armed && clearedRequests == releases + 1)
            precondition(phone.restarts == (["failed","rejected","cancel","denied","lostDuring","denyDuring"].contains(mode) ? 0 : 1))
            precondition(phone.localConnection.renewals == 0 && start.duration(to:ContinuousClock.now) <= .seconds(25))
            precondition(armCount - arms == (pass || mode == "postArm" ? 1 : 0))
            precondition(phone.connects == armCount - arms)
        }
        // Retry after manually changing radios must use the selected pairing,
        // fresh verification and a new snapshot, without starting another VPN.
        for mode in ["fresh","late","stale","noSnapshot","changedID","rejected","failed",
                     "disconnected","background","cancel","transport","shared","wasRejected"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.verificationResult = (1,"unreachable")
            phone.publishSnapshot = mode != "noSnapshot"
            phone.localConnection.usingExistingRoute = mode == "shared"
            if mode == "wasRejected" { phone.verificationResult = (2,"rejected") }
            if mode == "changedID" { phone.devices = [DeviceSummary(id:.init(rawValue:"other"))] }
            phone.backgrounded = mode == "background"
            phone.disconnectOnRestart = mode == "disconnected"
            phone.immediateResult = switch mode {
            case "rejected","failed","transport": mode
            case "late","cancel": "started"
            case "stale": nil
            default: "succeeded"
            }
            if mode == "stale" { phone.verificationResult = nil }
            ContinuousClock.tick = {
                if mode == "late" {
                    precondition(phone.connects == 0)
                    phone.verificationResult = (11,"succeeded")
                }
            }
            let run = Task { try await phone.waitForPhone(target,localRetry:true) }
            if mode == "cancel" { run.cancel() }
            do {
                try await run.value
                precondition(["fresh","late"].contains(mode) && phone.readyToStream && phone.opened == "one")
            } catch DiscoveryIssue.verificationRejected { precondition(["rejected","wasRejected"].contains(mode)) }
              catch DiscoveryIssue.verificationFailed { precondition(["failed","transport"].contains(mode)) }
              catch DiscoveryIssue.noResponse { precondition(["noSnapshot","stale","changedID"].contains(mode)) }
              catch GlideReconnectError.unavailable { precondition(["background","disconnected","shared"].contains(mode)) }
              catch is CancellationError { precondition(mode == "cancel") }
            ContinuousClock.tick = nil
            precondition(phone.connects == (["fresh","late"].contains(mode) ? 1 : 0))
            precondition(phone.localConnection.renewals == 0 && phone.localConnection.calls == 0 && phone.localConnection.recoveries == 0)
        }
        // Radio changes can briefly leave the selected phone unreachable.
        // Require both a new snapshot and a later native result after retry.
        for mode in ["recover", "lateSuccess", "stale", "wrongID", "noSnapshot", "rejected", "failed",
                     "shared", "disconnected", "background", "cancel", "repeated", "denied"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.verificationResult = (1,"unreachable")
            phone.immediateResult = "unreachable"
            let start = ContinuousClock.now
            SkyPhoneAnalytics.outcomes = []
            ContinuousClock.tick = {
                precondition(phone.connects == 0)
                if phone.restarts == 1 {
                    if mode == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
                    if mode == "shared" { phone.localConnection.usingExistingRoute = true }
                    if mode == "disconnected" { phone.localConnection.status = .disconnected }
                    if mode == "background" { phone.backgrounded = true }
                    if mode == "denied" { phone.denied = true }
                    if mode == "noSnapshot" { phone.publishSnapshot = false }
                    if mode == "lateSuccess" { phone.verificationResult = (11,"succeeded") }
                    if ["rejected","failed"].contains(mode) { phone.verificationResult = (11,mode) }
                } else if mode != "stale" {
                    if mode == "wrongID" { phone.devices = [DeviceSummary(id:.init(rawValue:"other"))] }
                    phone.verificationResult = (12,mode == "repeated" ? "transport" : "succeeded")
                }
            }
            let run = Task { try await phone.waitForPhone(target,localRetry:true) }
            do {
                try await run.value
                precondition(["recover","lateSuccess"].contains(mode) && phone.readyToStream && phone.opened == "one")
                if mode == "recover" { precondition(SkyPhoneAnalytics.outcomes.last == "radioRetryReady") }
            } catch DiscoveryIssue.verificationRejected { precondition(mode == "rejected") }
              catch DiscoveryIssue.verificationFailed { precondition(["failed","repeated","stale","background"].contains(mode)) }
              catch DiscoveryIssue.noResponse { precondition(["wrongID","noSnapshot"].contains(mode)) }
              catch DiscoveryIssue.localNetworkDenied { precondition(mode == "denied") }
              catch DiscoveryIssue.vpnDisconnected { precondition(mode == "disconnected") }
              catch GlideReconnectError.unavailable { precondition(["shared","background"].contains(mode)) }
              catch is CancellationError { precondition(mode == "cancel") }
            ContinuousClock.tick = nil
            precondition(phone.connects == (["recover","lateSuccess"].contains(mode) ? 1 : 0))
            precondition(phone.restarts == (["recover","stale","wrongID","noSnapshot","repeated"].contains(mode) ? 2 : 1))
            precondition(phone.localConnection.renewals == 0 && phone.localConnection.calls == 0 && phone.localConnection.recoveries == 0)
            precondition(start.duration(to:ContinuousClock.now) <= .seconds(5))
        }
        // Fail a saved session at the first-frame gate. Reopen only after
        // teardown and a new availability snapshot, with the original budget.
        for mode in ["recover", "repeat", "stale", "rejected", "nativeReject", "new", "expired",
                     "connect", "newConnect", "lateReject", "lostVPN", "background"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.publishSnapshot = mode != "stale"
            phone.rejectOnRestart = mode == "lateReject"
            phone.disconnectOnRestart = mode == "lostVPN"
            phone.stall = true
            let start = ContinuousClock.now
            var checks: [PhoneCheck] = []
            SkyPhoneAnalytics.outcomes = []
            ContinuousClock.tick = {
                if phone.closing { phone.closing = false; return }
                if phone.connecting {
                    phone.connecting = false
                    if ["connect", "newConnect"].contains(mode) && phone.connects == 1 {
                        phone.lastFailure = .secureConnectionFailed
                        return
                    }
                    phone.hasSession = true
                    if ["recover","new","connect","newConnect"].contains(mode) && phone.connects == 2 { phone.latestFrame = Frame() }
                } else if phone.hasSession && (phone.connects == 1 || mode != "expired") {
                    phone.hasSession = false
                    phone.closing = true
                    if mode == "background" { phone.backgrounded = true }
                    if mode == "nativeReject" { phone.verificationResult = (3,"rejected") }
                    phone.lastFailure = mode == "rejected" ? .peerAuthenticationFailed : .secureConnectionFailed
                }
            }
            do {
                try await phone.waitForPhone(target, savedPairing: !["new","newConnect"].contains(mode), check:{ checks.append($0) })
                precondition(["recover","new","connect","newConnect"].contains(mode) && phone.readyToStream)
                let gate = ["recover":"firstFrame", "new":"newPairing_firstFrame", "connect":"connection", "newConnect":"newPairing_connection"][mode]!
                precondition(SkyPhoneAnalytics.outcomes == [gate+"SecureRetry",gate+"Recovered"])
            } catch DiscoveryIssue.verificationRejected { precondition(["rejected","nativeReject","lateReject"].contains(mode)) }
              catch DiscoveryIssue.vpnDisconnected { precondition(mode == "lostVPN") }
              catch DiscoveryIssue.noResponse { precondition(mode == "stale") }
              catch GlideReconnectError.unavailable { precondition(["repeat","background","expired"].contains(mode)) }
            ContinuousClock.tick = nil
            precondition(phone.restarts == (["background","rejected","nativeReject"].contains(mode) ? 0 : 1))
            precondition(phone.connects == (["recover","new","connect","newConnect","repeat","expired"].contains(mode) ? 2 : 1))
            precondition(phone.opened == "one" && phone.stops == 0)
            if mode == "repeat" { precondition(checks.last == .firstFrame) }
            if ["expired","stale"].contains(mode) { precondition(start.duration(to:ContinuousClock.now) == .seconds(10)) }
        }
        for mode in ["transport", "timeout", "unreachable", "rejected", "failed", "repeat", "stale", "started", "late", "lateReject"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.devices[0].reachability = .unavailable
            phone.publishSnapshot = mode != "stale"
            SkyPhoneAnalytics.outcomes = []
            let start = ContinuousClock.now
            ContinuousClock.tick = {
                let seconds = start.duration(to: ContinuousClock.now).components.seconds
                if seconds == 1 {
                    let initial = ["started","late"].contains(mode) ? "started" :
                        (["repeat","stale","lateReject"].contains(mode) ? "transport" : mode)
                    phone.verificationResult = (1, initial)
                    if mode == "rejected" { phone.devices[0].reachability = .reachable }
                } else if mode == "late" && seconds == 4 {
                    phone.verificationResult = (2, "timeout")
                } else if phone.restarts == 1 && (mode != "late" || seconds == 6) {
                    phone.devices[0].reachability = .reachable
                    phone.verificationResult = (3, mode == "repeat" ? "transport" : mode == "lateReject" ? "rejected" : "succeeded")
                } else if mode == "repeat" && phone.restarts == 2 {
                    phone.verificationResult = (4,"transport")
                } else if mode == "started" && seconds == 4 {
                    phone.devices[0].reachability = .reachable
                    phone.verificationResult = (2, "succeeded")
                }
            }
            do {
                try await phone.waitForPhone(target)
                precondition(["transport","timeout","unreachable","started","late"].contains(mode))
                precondition(phone.connects == 1 && phone.opened == "one")
                if mode != "started" {
                    let cause = mode == "late" ? "timeout" : mode
                    precondition(SkyPhoneAnalytics.outcomes == ["verifyRetry_" + cause, "verifyRecovered"])
                }
            } catch DiscoveryIssue.verificationRejected { precondition(["rejected","lateReject"].contains(mode) && phone.connects == 0) }
              catch DiscoveryIssue.verificationFailed { precondition(["failed","repeat"].contains(mode) && phone.connects == 0) }
              catch DiscoveryIssue.noResponse { precondition(mode == "stale" && phone.connects == 0) }
            ContinuousClock.tick = nil
            precondition(phone.restarts == (["rejected","failed","started"].contains(mode) ? 0 : mode == "repeat" ? 2 : 1))
            precondition(start.duration(to: ContinuousClock.now) <= .seconds(10))
        }
        // Renewal is unavailable on shared or ambiguous paths. One delayed
        // browser may recover within the existing budget without replacing VPN.
        for mode in ["new","saved","lateSuccess","rejected","failed","cancel","background","stale","repeat"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.devices[0].reachability = .unavailable
            phone.localConnection.usingExistingRoute = mode != "new"
            let start = ContinuousClock.now
            SkyPhoneAnalytics.outcomes = []
            ContinuousClock.tick = {
                let t = Int(start.duration(to: ContinuousClock.now).components.seconds)
                if t <= 2 {
                    phone.verificationResult = (t,"transport")
                } else if t == 3 {
                    precondition(phone.restarts == 1 && phone.connects == 0)
                    phone.devices[0].reachability = .reachable
                    phone.publishSnapshot = mode != "stale"
                    if mode == "background" { phone.backgrounded = true }
                    if mode == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
                    phone.verificationResult = (t, ["failed","rejected"].contains(mode) ? mode :
                        mode == "lateSuccess" ? "succeeded" : "timeout")
                } else {
                    phone.verificationResult = (t,mode == "repeat" ? "transport" : "succeeded")
                }
            }
            let attempt = Task { @MainActor in try await phone.waitForPhone(target, savedPairing:mode != "new") }
            do {
                try await attempt.value
                precondition(["new","saved","lateSuccess"].contains(mode) && phone.readyToStream)
                if mode != "lateSuccess" { precondition(SkyPhoneAnalytics.outcomes.last == "browserRetryReady") }
            } catch DiscoveryIssue.verificationRejected { precondition(mode == "rejected") }
              catch DiscoveryIssue.verificationFailed { precondition(["failed","background","repeat"].contains(mode)) }
              catch DiscoveryIssue.noResponse { precondition(mode == "stale") }
              catch is CancellationError { precondition(mode == "cancel") }
            ContinuousClock.tick = nil
            precondition(phone.localConnection.renewals == 0 && phone.localConnection.calls == 0)
            precondition(phone.restarts == (["new","saved","repeat","stale"].contains(mode) ? 2 : 1))
            precondition(phone.connects == (["new","saved","lateSuccess"].contains(mode) ? 1 : 0))
            precondition(start.duration(to:ContinuousClock.now) <= .seconds(10))
        }
        // A late secure failure can spend the remaining second in teardown.
        // Keep the shared VPN intact and require a new verification and snapshot.
        for mode in ["recover", "priorRetry", "stale", "reject", "noSnapshot", "closing", "background", "stall"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.localConnection.usingExistingRoute = true
            phone.stall = true
            let start = ContinuousClock.now
            if mode == "priorRetry" { phone.devices[0].reachability = .unavailable }
            ContinuousClock.tick = {
                let elapsed = start.duration(to: ContinuousClock.now)
                if mode == "priorRetry" && elapsed == .seconds(1) {
                    phone.verificationResult = (1,"transport")
                } else if mode == "priorRetry" && elapsed == .seconds(2) {
                    phone.verificationResult = (2,"succeeded")
                    phone.devices[0].reachability = .reachable
                } else if elapsed == .seconds(9) {
                    precondition(phone.hasSession)
                    phone.hasSession = false
                    phone.closing = true
                    phone.lastFailure = .secureConnectionFailed
                    phone.publishSnapshot = mode != "noSnapshot"
                } else if elapsed == .seconds(10) {
                    phone.closing = mode == "closing"
                    phone.backgrounded = mode == "background"
                } else if elapsed == .seconds(11) && mode != "stale" {
                    precondition(phone.connects == 1)
                    phone.verificationResult = (3, mode == "reject" ? "rejected" : "succeeded")
                } else if phone.connecting {
                    phone.connecting = false
                    phone.hasSession = true
                    if phone.connects == 2 && mode != "stall" { phone.latestFrame = Frame() }
                }
            }
            do {
                try await phone.waitForPhone(target)
                precondition(["recover","priorRetry"].contains(mode) && phone.readyToStream)
            } catch DiscoveryIssue.verificationRejected { precondition(mode == "reject") }
              catch DiscoveryIssue.noResponse { precondition(["stale","noSnapshot"].contains(mode)) }
              catch GlideReconnectError.unavailable { precondition(["closing","background","stall"].contains(mode)) }
            ContinuousClock.tick = nil
            precondition(phone.connects == (["recover","priorRetry","stall"].contains(mode) ? 2 : 1))
            precondition(phone.localConnection.renewals == 0 && phone.localConnection.calls == 0)
            precondition(start.duration(to:ContinuousClock.now) <= .seconds(14))
        }
        // A first-frame failure must get a fresh positive verification even
        // if the browser publishes a reachable snapshot immediately.
        for mode in ["verified","stale","rejected"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.stall = true
            phone.localConnection.renewal = {}
            SkyPhoneAnalytics.outcomes = []
            ContinuousClock.tick = {
                if phone.connecting {
                    phone.connecting = false
                    phone.hasSession = true
                    if phone.connects == 2 { phone.latestFrame = Frame() }
                } else if phone.hasSession {
                    phone.hasSession = false
                    phone.lastFailure = .secureConnectionFailed
                } else if phone.restarts > 0 && mode != "stale" {
                    phone.verificationResult = (1, mode == "rejected" ? "rejected" : "succeeded")
                }
            }
            do {
                try await phone.waitForPhone(target, savedPairing:false)
                precondition(mode == "verified" && phone.readyToStream && phone.connects == 2)
                precondition(SkyPhoneAnalytics.outcomes.last == "routeRecovered")
            } catch DiscoveryIssue.verificationRejected { precondition(mode == "rejected" && phone.connects == 1) }
              catch DiscoveryIssue.noResponse { precondition(mode == "stale" && phone.connects == 1) }
            precondition(phone.localConnection.renewals == 1)
            ContinuousClock.tick = nil
        }
        for mode in ["recover","twice","limit","rejected","shared","cancel","background"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.devices[0].reachability = .unavailable
            phone.localConnection.usingExistingRoute = mode == "shared"
            let start = ContinuousClock.now
            phone.localConnection.renewal = {
                if mode == "rejected" { phone.verificationResult = (99,"rejected") }
                if mode == "background" { phone.backgrounded = true }
                if mode == "cancel" { withUnsafeCurrentTask { $0?.cancel() } }
            }
            ContinuousClock.tick = {
                let succeeds = (mode == "recover" && phone.localConnection.renewals == 1) ||
                               (mode == "twice" && phone.localConnection.renewals == 2)
                phone.verificationResult = (phone.restarts + 1, succeeds ? "succeeded" : "timeout")
                if succeeds { phone.devices[0].reachability = .reachable }
            }
            let attempt = Task { @MainActor in try await phone.waitForPhone(target) }
            do {
                try await attempt.value
                precondition(["recover","twice"].contains(mode) && phone.connects == 1 && phone.readyToStream)
            } catch is CancellationError { precondition(mode == "cancel") }
              catch DiscoveryIssue.verificationFailed { precondition(["limit","shared"].contains(mode)) }
              catch DiscoveryIssue.verificationRejected { precondition(mode == "rejected") }
              catch GlideReconnectError.unavailable { precondition(mode == "background") }
            ContinuousClock.tick = nil
            precondition(phone.localConnection.renewals == (mode == "shared" ? 0 : ["twice","limit"].contains(mode) ? 2 : 1))
            if !["recover","twice"].contains(mode) { precondition(phone.connects == 0) }
            precondition(start.duration(to:ContinuousClock.now) <= .seconds(10))
        }
        // The previous snapshot can still show reachable during a new verification.
        let checking = ProbeModel()
        checking.discoveryActive = true
        checking.verificationResult = (1, "started")
        ContinuousClock.tick = { checking.verificationResult = (2, "rejected") }
        do { try await checking.waitForPhone(target); fatalError("opened before verification finished") }
        catch DiscoveryIssue.verificationRejected { precondition(checking.connects == 0) }
        ContinuousClock.tick = nil
        // A VPN restart must be suppressed before it happens, even if
        // setup would independently reject the result after the await.
        for mode in ["background","closing","session","connecting","blocked","rejected"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.devices[0].reachability = .unavailable
            phone.localConnection.status = .disconnected
            phone.localConnection.onReload = { [unowned phone] in
                switch mode {
                case "background": phone.backgrounded = true
                case "closing": phone.closing = true
                case "session": phone.hasSession = true
                case "connecting": phone.connecting = true
                case "blocked": phone.canStart = false
                default: phone.lastFailure = .pairingRejected
                }
            }
            phone.localConnection.recover = { fatalError("Late VPN start: " + mode) }
            do { try await phone.waitForPhone(phone.devices[0]); fatalError(mode) }
            catch DiscoveryIssue.vpnDisconnected {}
            precondition(phone.localConnection.recoveries == 1 && phone.connects == 0)
        }
        for mode in ["ok","stale","stillDown","cancel","rejectDuringRecovery","rejectOnRecoveryRestart","failDuringRecovery","unreachableOnRecoveryRestart"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.devices[0].reachability = .unavailable
            phone.localConnection.status = .disconnected
            phone.localConnection.recover = { [unowned phone] in
                if mode != "stillDown" { phone.localConnection.status = .connected }
                if mode != "stillDown" { phone.devices[0].reachability = .reachable }
                if mode == "cancel" { phone.backgrounded = true }
                if mode == "stale" { phone.publishSnapshot = false }
                if mode == "rejectOnRecoveryRestart" { phone.immediateResult = "rejected" }
                if mode == "unreachableOnRecoveryRestart" { phone.immediateResult = "unreachable" }
                if mode == "failDuringRecovery" { phone.verificationResult = (9, "failed") }
                if mode == "rejectDuringRecovery" { phone.verificationResult = (9, "rejected") }
            }
            do {
                try await phone.waitForPhone(phone.devices[0])
                precondition(mode == "ok" && phone.connects == 1)
            } catch {
                precondition(mode != "ok" && phone.connects == 0, mode)
                if mode == "rejectOnRecoveryRestart" { precondition(error as? DiscoveryIssue == .verificationRejected) }
                if ["unreachableOnRecoveryRestart","failDuringRecovery"].contains(mode) {
                    precondition(error as? DiscoveryIssue == .verificationFailed)
                }
            }
            if mode == "rejectDuringRecovery" { precondition(phone.restarts == 1) } // only the initial browser refresh
            precondition(phone.localConnection.recoveries == 1)
        }
        // A verdict can arrive between the last discovery poll and the VPN recovery read.
        for result in ["rejected", "failed", "transport", "old"] {
            let phone = ProbeModel()
            phone.discoveryActive = true
            phone.devices[0].reachability = .unavailable
            phone.localConnection.status = .disconnected
            if result == "old" { phone.verificationResult = (1, "rejected") }
            SkyPhoneAnalytics.onDisconnect = {
                if result != "old" { phone.verificationResult = (2, result) }
            }
            defer { SkyPhoneAnalytics.onDisconnect = nil }
            phone.localConnection.recover = { [unowned phone] in
                phone.localConnection.status = .connected
                phone.devices[0].reachability = .reachable
                phone.verificationResult = nil
            }
            let permitted = result == "transport" || result == "old"
            do {
                try await phone.waitForPhone(phone.devices[0])
                precondition(permitted, result)
            } catch DiscoveryIssue.verificationRejected { precondition(result == "rejected") }
              catch DiscoveryIssue.verificationFailed { precondition(result == "failed") }
            precondition(phone.localConnection.recoveries == (permitted ? 1 : 0))
            precondition(phone.connects == (permitted ? 1 : 0))
        }
        print("Discovery and preparation deadlines, overlap, cancellation, cleanup, reconnect, repeated screenshot sessions and landscape frame freshness passed")
    }
}
SWIFT
swiftc -swift-version 6 "$tmp/reconnect.swift" "$tmp/test.swift" -o "$tmp/test"
"$tmp/test"

# Pause the real restart at the diagnostics actor hop. Returning to the
# foreground must never reattach the old stream during that pause.
sed -n '/^enum GlideReconnectError:/,/^}$/p' Examples/CellUseDemo/GlideReconnect.swift > "$tmp/turnover.swift"
cat >> "$tmp/turnover.swift" <<'SWIFT'

@MainActor final class Diagnostics {
    var barrier: CheckedContinuation<Void,Never>?
    var generation = 0
    func replaceDiscovery() async -> Int {
        precondition(barrier == nil, "Unexpected overlapping replacements")
        generation += 1
        await withCheckedContinuation { barrier = $0 }
        return generation
    }
}
@MainActor final class Fixture {
    let availability = AvailabilityObserver<[Device]>()
    let routeDiagnostics: Diagnostics? = Diagnostics()
    var canStart=true, backgrounded=false, discoveryStoppedByUser=false
    var client: Int? = 0
    var freshClient: ((Int,String)throws->Int)? = {id,_ in id}
    var pairingHostName="demo"

    struct Device:Sendable {
        enum Reach:Sendable {case reachable,unavailable}
        var reachability=Reach.reachable
        let source:Int
    }
    var discoveryEndReason:AvailabilityObserver<[Device]>.EndReason?
    var devices:[Device]=[]
    var discoveryMessage="", discoveryActive=false, initialized=true
    var discoveryStarts=0, discoverySnapshots=0
    func refreshDiagnostics() async {}
    func foreground() {if !discoveryStoppedByUser {startDiscovery()}}
    func stop() async {
        discoveryStoppedByUser=true
        await availability.stop()
    }
SWIFT
model=Examples/CellUseDemo/ProbeModel.swift
sed -n '/private var replacingDiscovery = false/p; /^    func restartPhoneDiscovery(/,/^    }$/p; /^    func startDiscovery()/,/^    }$/p' "$model" | sed 's/@ObservationIgnored //' >> "$tmp/turnover.swift"
cat >> "$tmp/turnover.swift" <<'SWIFT'

}
extension Int {
    func availability()->AsyncStream<[Fixture.Device]> {
        AsyncStream { $0.yield([.init(source:self)]) }
    }
}
@main struct Main {
 @MainActor static func main() async throws {
    for mode in ["foreground","stop","cancel","background","stopCancel"] {
        let f=Fixture()
        f.startDiscovery()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while f.discoverySnapshots==0 { precondition(ContinuousClock.now < deadline); await Task.yield() }
        let task=Task {try await f.restartPhoneDiscovery()}
        while f.routeDiagnostics!.barrier==nil {precondition(ContinuousClock.now < deadline); await Task.yield()}
        if mode.hasPrefix("stop") {await f.stop()}
        do {
            try await f.restartPhoneDiscovery()
            fatalError("Second replacement should report busy")
        } catch GlideReconnectError.busy {}
        if mode=="cancel" || mode=="stopCancel" {task.cancel()}
        if mode=="background" {f.backgrounded=true} else {f.foreground()}
        f.routeDiagnostics!.barrier!.resume()
        do {try await task.value} catch is CancellationError {}
        if mode != "foreground" {precondition(!f.discoveryActive)}
        if mode.hasPrefix("stop") {f.foreground(); precondition(!f.discoveryActive)}
        if mode=="foreground" { precondition(f.discoveryActive) }
        f.backgrounded=false
        f.startDiscovery()
        while f.discoverySnapshots<2 {precondition(ContinuousClock.now < deadline); await Task.yield()}
        precondition(f.devices.first?.source==1 && f.discoveryStarts==2)
        await f.stop()
        precondition(f.devices.first?.reachability == .unavailable)
        print(mode,"pass")
    }
 }
}
SWIFT
swiftc -swift-version 6 Runtime/Sources/PhoneProbeCore/AvailabilityObserver.swift "$tmp/turnover.swift" -o "$tmp/turnover"
"$tmp/turnover"
