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
grep -A1 'case .developerImageUnavailable:' Examples/CellUseDemo/GlideHome.swift | grep -qF 'Settings → Phone control → Reconnect → Prepare iPhone'
sed -e '/func waitForPhone/,$s/Task.sleep(for: min(.*$/ContinuousClock.poll()/' -e '/^import DeviceHub/d' -e '/^import NetworkExtension/d' -e 's/UserDefaults.standard/MockDefaults.shared/g' Examples/CellUseDemo/GlideReconnect.swift > "$tmp/reconnect.swift"
cat > "$tmp/test.swift" <<'SWIFT'
import Foundation
// Replace only time and polling in waitForPhone. Keep its production budgets.
@MainActor enum ContinuousClock {
    typealias Instant = _Concurrency.ContinuousClock.Instant
    static var now = _Concurrency.ContinuousClock.now
    static var pause = false
    static var tick: (() -> Void)?
    static func poll() async throws {
        try Task.checkCancellation()
        now = now.advanced(by:.seconds(1))
        tick?()
        if pause { try await Task.sleep(for: .seconds(5)) }
        await Task.yield()
    }
}
@MainActor var owner: UInt64 = 0
@MainActor var armed = false
@MainActor var clearedRequests = 0
@MainActor func skyphone_prepare_ddi(_ id: UnsafePointer<CChar>?) -> UInt64 {
    guard owner == 0 else { return 0 }
    precondition(id.map { String(cString:$0) } == "two")
    owner = UInt64(clearedRequests + 1)
    return owner
}
@MainActor func skyphone_arm_ddi(_ token: UInt64) -> Bool {
    precondition(token != 0 && token == owner && !armed)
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
    static func discovery(_ outcome: String, restarted: Bool) { outcomes.append(outcome) }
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
    enum Status { case connected, disconnected }
    var status = Status.connected
    var calls = 0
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
    func connectLocalVPN() async throws { try await localConnection.connect(displayName:"SkyPhone") }
    var devices = [DeviceSummary(id:.init(rawValue:"one"))]
    var opened:String?
    enum Failure { case peerAuthenticationFailed, pairingRejected }
    var lastFailure: Failure?
    var fail = false, stall = false
    var openedAt: _Concurrency.ContinuousClock.Instant?
    var frameOrientation = Frame.Metadata.Orientation.portrait
    var stops = 0, restarts = 0
    var verificationResult: (Int, String)?
    func verification(for id: String) async -> (Int, String)? { verificationResult }
    func restartPhoneDiscovery() async throws { restarts += 1; startDiscovery() }
    var denied = false
    struct Probe { let denied: Bool; func stop() {} }
    func phoneNetworkProbe() -> Probe { Probe(denied: denied) }

    func stop() async { stops += 1; discoveryActive = false; hasSession = false; latestFrame = nil }
    func prepare() async { initialized = true }
    func startDiscovery() { discoveryActive = true }
    func connect(to device:DeviceSummary) {
        opened = device.id.rawValue
        openedAt = ContinuousClock.now
        if stall { connecting = true; return }
        if !fail { hasSession = true; latestFrame = Frame(metadata: .init(orientation: frameOrientation)) }
    }
}
@main struct Test {
    @MainActor static func main() async throws {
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
        print("Discovery and preparation deadlines, overlap, cancellation, cleanup, reconnect, repeated screenshot sessions and landscape frame freshness passed")
    }
}
SWIFT
swiftc -swift-version 6 "$tmp/reconnect.swift" "$tmp/test.swift" -o "$tmp/test"
"$tmp/test"
