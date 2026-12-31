import Foundation

// Keep timings, app build and fixed categories only. No command payloads or message text.
struct GlideReport: Codable, Sendable {
    enum End: String, Codable {
        case sharingCancelled, sharingStopped, sharingBackgrounded, sharingFirstFrameTimeout
        case sharingPickerTimeout, sharingPanelTimeout, sharingUnavailable, sharingInterrupted
        case stopped, setupInterrupted, connectionFailed, phoneDisconnected, channelClosed
        case serviceEnded, serviceError, confirmation, safetyBlocked, hangup, invalidEvent, replyFailed
    }
    // Never send raw service payloads, descriptions or identifiers to analytics.
    enum ServiceCode: String {
        case invalid_event, invalid_request_error, invalid_session, client_upgrade_required
        case server_error, internal_error, rate_limit_exceeded, rate_limit_error, insufficient_quota
        case usage_limit_reached, session_expired, session_timeout, authentication_error, invalid_parameter
        case unclassified

        func message(afterAction: Bool) -> String {
            let reason: String
            switch self {
            case .rate_limit_exceeded, .rate_limit_error:
                reason = "ChatGPT is rate limiting this session."
            case .usage_limit_reached, .insufficient_quota:
                reason = "ChatGPT reported a usage limit."
            default:
                return "The service returned an error. Check the last action before starting again."
            }
            return reason + (afterAction ? " Check the last action before trying again later." : " Try again later.")
        }
    }
    enum Kind: String, Codable {
        case launch, shortcut, home, move, click, drag, hold, scroll, hotkey, press, text, release
        case wait, sleep, inspect, confirm, hangup, feedback, unknown
        init(command: String?) {
            guard let command, command.hasPrefix("computer.") else { self = .unknown; return }
            self = Kind(rawValue:String(command.dropFirst(9))) ?? .unknown
        }
    }
    enum Result: String, Codable {
        case accepted, processed, ended, paused, oldView, frameTimeout, noVisibleChange, screenChanged, safetyCheck
        case controlChanged, unreadable
        case inputUnavailable, invalidAction, unsupported, deliveryFailed, contextChanged
    }
    enum LinkPath: String, Codable {
        var blocksRepeat: Bool { self == .serviceUnavailable || self == .launchRejected || self == .appNotMatched }
        var needsVerification: Bool { self == .launchTimeout || self == .launchExpired || self == .launchRejected }
        case alarmShortcut
        case paired, serviceUnavailable, launchRejected, launchTimeout, launchExpired, appNotMatched
        case foreground, background, foregroundUnknown, backgroundUnknown
        case foregroundUniversal, backgroundUniversal
        var label: String {
            switch self {
            case .alarmShortcut: "Alarm shortcut"
            case .paired: "Paired launch accepted"
            case .serviceUnavailable: "App service unavailable"
            case .launchRejected: "App service declined or couldn’t confirm the launch"
            case .launchTimeout: "App service timed out"
            case .launchExpired: "Launch request expired"
            case .appNotMatched: "No unique installed app matched the name"
            case .foreground: "Foreground · registered link"
            case .background: "Background · registered link"
            case .foregroundUnknown: "Foreground · unrecognized link"
            case .backgroundUnknown: "Background · unrecognized link"
            case .foregroundUniversal: "Foreground · universal link fallback"
            case .backgroundUniversal: "Background · universal link fallback"
            }
        }
    }
    enum Scroll: String, Codable { case fineUp, fineDown, normalUp, normalDown, largeUp, largeDown, horizontal }
    enum Notice: String, Codable { case help, progress, done, reply, cleared }
    enum StaleSource: String, Codable { case owner, transition, navigation, captureGap, appSwitch, inputRevision, geometry, refresh, confirmationTimeout }
    enum PressForm: String, Codable {
        case returnKey, enterKey, newline, character, backwardDelete, forwardDelete, otherKey, other
        init(_ body: [String:Any]) {
            if let key = body["key"] as? String {
                switch key.lowercased() {
                case "backspace", "deletebackward": self = .backwardDelete
                case "delete", "forwarddelete": self = .forwardDelete
                case "return": self = .returnKey
                case "enter": self = .enterKey
                default: self = .otherKey
                }
            } else if let value = body["character"] as? String {
                self = ["\n","\r","\r\n"].contains(value) ? .newline : .character
            } else { self = .other }
        }
    }
    struct LaunchObservation: Codable {
        var streamFrames = 0
        var screenshots = 0
        var extraComparisons = 0
        var lastSampleMs: Int?
        var unchanged = false
    }
    var lastLaunchObservation: LaunchObservation?
    // Snapshot eligibility separately from app service registration. No app
    // names, peer identifiers, command contents, or raw native values.
    enum LaunchState: String, Codable {
        case inactive, suspended, registered, missingService, unknown

        init(native: UInt32, inputReady: Bool) {
            switch native {
            case 0: self = inputReady ? .inactive : .suspended
            case 1: self = .registered
            case 2: self = .missingService
            default: self = .unknown
            }
        }
    }
    var launchAtOffer: LaunchState?
    var launchAtFirstFrame: LaunchState?
    var directLaunchAdvertised: Bool?
    var lastRejectedViewRefreshMs: Int?
    struct Action: Codable {
        let atMs: Int
        let durationMs: Int
        let kind: Kind
        let result: Result
        var scroll: Scroll?
        var notice: Notice?
        var islandRequested: Bool?
        var screenMs: Int?
        var queueMs: Int?
        var batch: Int?
        var timedOut: Bool?
        var link: LinkPath?
        var pickupMs: Int?
        var serviceMs: Int?
        var staleSource: StaleSource?
        var rejectedPress: PressForm?

        // A rendered change alone cannot identify the destination. Keep
        // the original receipt and historical records intact.
        var resultLabel: String {
            if kind == .launch, result == .deliveryFailed, link?.needsVerification == true, screenMs != nil {
                return "Screen changed · App not verified"
            }
            return result.rawValue
        }
    }
    // Never persist event identifiers, free-form messages or server payloads.
    var serviceCode: String?
    var serviceErrorCount: Int?
    var errorReferencesLastReply: Bool?
    var errorAfterReplyMs: Int?
    var errorQueueMs: Int?
    var startedAt: Date?
    var build: String?
    var usageChange: [AccountUsage.Change]?
    struct Performance: Codable {
        var rendered = 0, skipped = 0, renderMs = 0
        var batches = 0, frameWaitMs = 0, commandMs = 0, sleepMs = 0
        var inputFrames: Int?
        var deliveredFrames: Int?
        var microphoneSignal: Bool?
        var inputMuted: Bool?
        var builtInInput: Bool?
        var recordingOnlySignal: Bool?
        var inputStatus: Int32?
        var audioPackets: Int?
        var videoPackets: Int?
        var audioSampleMs: Int?
        var signalDetected: Bool?
        var audioRestarts: Int?
        var tapFrames: Int?
        var tapDelayMs: Int?
        var movingFrames: Int?
        var settleLimitHits: Int?
        var navigationFrames: Int?
        var navigationDelayMs: Int?
        var navigationTimeouts: Int?
        var firstInputMs: Int?
        var lastInputMs: Int?
        var inputSpanMs: Int? {
            guard let firstInputMs, let lastInputMs, lastInputMs > firstInputMs else { return nil }
            return lastInputMs - firstInputMs
        }
    }
    var performance: Performance?
    var end: End?
    var durationMs = 0, sharingMs = 0, frames = 0, maxFrameAgeMs = 0
    var connectionMs: Int?
    var phoneSetupMs: Int?
    var firstSoundMs: Int?
    var frameAgeTotalMs = 0, interruptions = 0, pauses = 0, stalls = 0
    var accepted = 0, declined = 0, omitted = 0
    var actions = [Action]()
    var fps: Double { sharingMs > 0 ? Double(frames)*1000/Double(sharingMs) : 0 }
    var meanFrameAgeMs: Int { frames > 0 ? frameAgeTotalMs/frames : 0 }
}

@MainActor final class GlideDiagnostics {
    private let file: URL
    private let store = DiagnosticsStore()
    private var usageTask: Task<Void,Never>?
    private var baseline: AccountUsage?

    func waitForUsage() async { await usageTask?.value }

    func measureStart(_ meter: Task<AccountUsage?,Never>) {
        usageTask?.cancel()
        baseline = nil
        usageTask = Task {
            let snapshot = await meter.value
            guard !Task.isCancelled, report.connectionMs == nil else { return }
            baseline = snapshot
        }
    }

    func measureEnd(_ account: GlideAccount) {
        usageTask?.cancel()
        guard let baseline else { return }
        usageTask = Task {
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            guard let after = await account.usage(), !Task.isCancelled else { return }
            report.usageChange = after.changes(since:baseline)
            persistSync(report)
        }
    }
    private var lastReply: (id: String, sent: Double)?
    func sentReply(id: String, at time: Double) {
        lastReply = (id,time)
    }
    var lastServiceCode: GlideReport.ServiceCode {
        report.serviceCode.flatMap(GlideReport.ServiceCode.init(rawValue:)) ?? .unclassified
    }

    func terminalServiceCode(for end: GlideReport.End) -> GlideReport.ServiceCode? {
        end == .serviceError ? lastServiceCode : nil
    }

    func serviceError(_ event: [String:Any], arrival: Double) {
        report.serviceErrorCount = (report.serviceErrorCount ?? 0) + 1
        report.errorReferencesLastReply = nil
        report.errorAfterReplyMs = nil
        let detail = event["error"] as? [String:Any]
        let candidates = [detail?["code"],event["code"],detail?["type"],event["error"]]
        let code = candidates.compactMap { ($0 as? String).flatMap(GlideReport.ServiceCode.init(rawValue:)) }.first
        report.serviceCode = (code ?? .unclassified).rawValue
        report.errorQueueMs = max(0,Int((ProcessInfo.processInfo.systemUptime-arrival)*1000))
        if let lastReply {
            report.errorAfterReplyMs = Int((arrival-lastReply.sent)*1000)
            if let ref = (detail?["event_id"] ?? event["client_event_id"]) as? String {
                report.errorReferencesLastReply = ref == lastReply.id
            }
        }
    }
    // Process cost during active sharing, including non-render work. No per-frame polling.
    private static func cpuMS() -> Int? {
        #if canImport(Darwin)
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        func ms(_ t: timeval) -> Int { Int(t.tv_sec) * 1000 + Int(t.tv_usec) / 1000 }
        return ms(usage.ru_utime) + ms(usage.ru_stime)
        #else
        return nil
        #endif
    }
    private var cpuStart: Int?
    private var cpuTotal: Int? = 0
    private var approvals = 0, localHelp = 0, remoteHelp = 0
    func approvalPresented() { approvals += 1 }
    func helpPresented(remote: Bool) {
        if remote { remoteHelp += 1 } else { localHelp += 1 }
    }
    private func closeCPUInterval() {
        defer { cpuStart = nil }
        guard let start = cpuStart, let end = Self.cpuMS(), end >= start else {
            cpuTotal = nil
            return
        }
        cpuTotal? += end - start
    }
    var sessionMetrics: [String:Int] {
        guard report.end != nil, report.sharingMs > 0 else { return [:] }
        var metrics = ["sharing_ms":report.sharingMs, "published_frames":report.frames,
                       "capture_stalls":report.stalls, "approval_prompts":approvals,
                       "local_help_notices":localHelp, "remote_help_notices":remoteHelp]
        if let cpuTotal { metrics["sharing_process_cpu_ms"] = cpuTotal }
        if let perf = report.performance {
            metrics["render_attempts"] = perf.rendered
            metrics["render_skipped"] = perf.skipped
            metrics["render_elapsed_ms"] = perf.renderMs
        }
        return metrics
    }
    private var report = GlideReport()
    private var origin = 0.0, lastWrite = 0.0
    private var sharingSince: Int?
    private var stalled = false
    private var elapsed: Int { Int((ProcessInfo.processInfo.systemUptime-origin)*1000) }

    init(directory: URL = URL.applicationSupportDirectory.appending(path:"Glide")) {
        file = directory.appending(path:"last-run.json")
    }
    func load() -> GlideReport? {
        store.drain()
        guard let data = try? Data(contentsOf:file) else { return nil }
        return try? JSONDecoder().decode(GlideReport.self,from:data)
    }
    private var archives: [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at:file.deletingLastPathComponent(),
            includingPropertiesForKeys:nil)) ?? []
        return urls.filter { $0.lastPathComponent.hasPrefix("session-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    func history() -> [GlideReport] {
        store.drain()
        return ([file] + archives).prefix(20).compactMap { url in
            guard let data = try? Data(contentsOf:url),
                  var record = try? JSONDecoder().decode(GlideReport.self,from:data) else { return nil }
            if record.startedAt == nil {
                record.startedAt = try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
            }
            return record
        }
    }
    private func archiveLast() {
        store.drain()
        let fs = FileManager.default
        guard fs.fileExists(atPath:file.path) else { return }
        let next = (archives.first.flatMap { Int($0.deletingPathExtension().lastPathComponent.dropFirst(8)) } ?? 0) + 1
        let path = file.deletingLastPathComponent().appending(path:String(format:"session-%012ld.json",next))
        do {
            try fs.copyItem(at:file,to:path)
            for older in archives.dropFirst(19) { try fs.removeItem(at:older) }
        } catch { print("Could not archive the previous run.") }
    }
    func delete() throws {
        usageTask?.cancel()
        let items = archives + [file]
        try store.clearSync {
            for item in items where FileManager.default.fileExists(atPath:item.path) {
                try FileManager.default.removeItem(at:item)
            }
        }
    }
    func start(at uptime: Double, tappedAt: Double? = nil) {
        usageTask?.cancel()
        archiveLast()
        lastReply = nil
        origin = uptime
        cpuStart = nil
        cpuTotal = 0
        approvals = 0
        localHelp = 0
        remoteHelp = 0
        report = GlideReport()
        report.startedAt = Date()
        report.build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String
        report.performance = .init()
        report.performance?.movingFrames = 0
        report.performance?.settleLimitHits = 0
        report.performance?.tapFrames = 0
        report.performance?.tapDelayMs = 0
        if let tappedAt { report.phoneSetupMs = max(0,Int((uptime-tappedAt)*1000)) }
        sharingSince = nil
        stalled = false
        lastWrite = ProcessInfo.processInfo.systemUptime
        persistSync(report)
    }
    func connected() { report.connectionMs = elapsed }
    func firstSound() {
        if report.firstSoundMs == nil, let setup = report.phoneSetupMs {
            report.firstSoundMs = setup + elapsed
        }
    }
    func interruption() { report.interruptions += 1; save() }
    func sharing(_ on: Bool) {
        if on {
            guard sharingSince == nil else { return }
            cpuStart = Self.cpuMS()
            sharingSince = elapsed
        }
        else if let start = sharingSince {
            closeCPUInterval()
            report.sharingMs += elapsed-start
            sharingSince = nil
            report.pauses += 1
            save()
        }
    }
    func tick(unavailable: Bool) {
        if unavailable && !stalled && sharingSince != nil { report.stalls += 1 }
        stalled = unavailable
        if ProcessInfo.processInfo.systemUptime-lastWrite >= 5 { save() }
    }
    func route(muted: Bool, builtIn: Bool, recordingOnly: Bool, signal: Bool) {
        if report.performance?.inputMuted != true { report.performance?.inputMuted = muted }
        report.performance?.builtInInput = builtIn
        if recordingOnly && report.performance?.recordingOnlySignal != true {
            report.performance?.recordingOnlySignal = signal
        }
    }
    func input(frames: Int, forwarded: Int, signal: Bool, status: Int32) {
        let prior = report.performance?.inputFrames ?? 0
        let sent = report.performance?.deliveredFrames ?? 0
        report.performance?.inputFrames = max(prior,frames)
        report.performance?.deliveredFrames = max(sent,forwarded)
        if report.performance?.microphoneSignal != true { report.performance?.microphoneSignal = signal }
        if status != 0 { report.performance?.inputStatus = status }
    }
    func media(audio: Int, video: Int, seconds: Double?, energy: Double?) {
        report.performance?.audioPackets = audio
        report.performance?.videoPackets = video
        if let seconds, seconds.isFinite && (0...86400).contains(seconds) {
            report.performance?.audioSampleMs = Int(seconds*1000)
        }
        if let energy, energy.isFinite, report.performance?.signalDetected != true {
            report.performance?.signalDetected = energy > 0
        }
    }
    func restartedAudio() {
        let count = report.performance?.audioRestarts ?? 0
        report.performance?.audioRestarts = count + 1
    }
    private func markScreen(delay: TimeInterval) {
        guard let index = report.actions.lastIndex(where:{ $0.result == .accepted || $0.link?.needsVerification == true }) else { return }
        report.actions[index].screenMs = Int(max(0,delay)*1000)
    }
    func tapFrame(delay: TimeInterval) {
        markScreen(delay:delay)
        report.performance?.tapFrames? += 1
        report.performance?.tapDelayMs? += Int(delay*1000)
    }
    func render(since start: Double, skipped: Bool, moving: Bool = false, settleLimit: Bool = false) {
        if settleLimit { report.performance?.settleLimitHits? += 1 }
        if moving { report.performance?.movingFrames? += 1 }
        report.performance?.rendered += 1
        report.performance?.renderMs += Int((ProcessInfo.processInfo.systemUptime-start)*1000)
        if skipped && !moving { report.performance?.skipped += 1 }
    }
    func navigationFrame(delay:TimeInterval) {
        markScreen(delay:delay)
        guard var perf = report.performance else { return }
        perf.navigationFrames = (perf.navigationFrames ?? 0)+1
        perf.navigationDelayMs = (perf.navigationDelayMs ?? 0)+Int(max(0,delay)*1000)
        report.performance = perf
    }
    func navigationTimeout() {
        let count = report.performance?.navigationTimeouts ?? 0
        report.performance?.navigationTimeouts = count+1
    }
    func beginLaunchObservation() { report.lastLaunchObservation = .init() }
    func launchComparison() { report.lastLaunchObservation?.extraComparisons += 1 }
    func launchObservation(stream: Bool, unchanged: Bool, delay: TimeInterval) {
        if stream { report.lastLaunchObservation?.streamFrames += 1 }
        else { report.lastLaunchObservation?.screenshots += 1 }
        report.lastLaunchObservation?.lastSampleMs = Int(max(0,delay)*1000)
        report.lastLaunchObservation?.unchanged = unchanged
    }
    func launchCapability(_ state: GlideReport.LaunchState) {
        report.launchAtOffer = state
        report.directLaunchAdvertised = state == .registered
        report.launchAtFirstFrame = nil
    }
    func refreshedView(after milliseconds: Int) { report.lastRejectedViewRefreshMs = milliseconds }
    func batch() { report.performance?.batches += 1 }
    func frameWait(since start: Double) {
        report.performance?.frameWaitMs += Int((ProcessInfo.processInfo.systemUptime-start)*1000)
    }
    func frame(age: TimeInterval, launchState: @autoclosure () -> GlideReport.LaunchState? = nil) {
        if report.launchAtFirstFrame == nil { report.launchAtFirstFrame = launchState() }
        let ms = Int(max(0,age)*1000)
        report.frames += 1
        report.frameAgeTotalMs += ms
        report.maxFrameAgeMs = max(ms,report.maxFrameAgeMs)
    }
    func record(_ kind: GlideReport.Kind, _ result: GlideReport.Result, since start: Double, arrival: Double? = nil, scroll: GlideReport.Scroll? = nil, notice: GlideReport.Notice? = nil, islandRequested: Bool? = nil, link: GlideReport.LinkPath? = nil, pickupMs: Int? = nil, serviceMs: Int? = nil, staleSource: GlideReport.StaleSource? = nil, rejectedPress: GlideReport.PressForm? = nil) {
        let at = Int((start-origin)*1000)
        let end = elapsed
        report.performance?.commandMs += end-at
        if (kind == .sleep || kind == .wait) && result == .processed {
            report.performance?.sleepMs += end-at
        }
        switch result {
        case .accepted:
            report.accepted += 1
            if report.performance?.firstInputMs == nil { report.performance?.firstInputMs = at }
            report.performance?.lastInputMs = end
        case .processed, .ended: break
        default: report.declined += 1
        }
        if report.actions.count >= 512 { report.actions.removeFirst(); report.omitted += 1 }
        report.actions.append(.init(atMs:at,durationMs:end-at,kind:kind,result:result,
                                    scroll:scroll,notice:notice,islandRequested:islandRequested,queueMs:arrival.map { max(0,Int((start-$0)*1000)) },
                                    batch:report.performance?.batches,timedOut:result == .frameTimeout ? true : nil,link:link,pickupMs:pickupMs,serviceMs:serviceMs,
                                    staleSource:staleSource,rejectedPress:rejectedPress))
    }
    func finish(_ reason: GlideReport.End) {
        report.end = reason
        report.durationMs = elapsed
        if let start = sharingSince { closeCPUInterval(); report.sharingMs += report.durationMs-start }
        sharingSince = nil
        persistSync(report)
    }
    private func save() {
        lastWrite = ProcessInfo.processInfo.systemUptime
        var snapshot = report
        snapshot.durationMs = elapsed
        if let start = sharingSince { snapshot.sharingMs += snapshot.durationMs-start }
        // Keep periodic checkpoints off the main actor so live replies and waveform updates never stall on flash I/O.
        store.saveAsync(snapshot,to:file)
    }
    private func persistSync(_ snapshot: GlideReport) {
        store.saveSync(snapshot,to:file)
    }
}

private final class DiagnosticsStore: @unchecked Sendable {
    private let queue = DispatchQueue(label:"skydive.diagnostics.store",qos:.utility)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var directoryPrepared = false

    func saveAsync(_ snapshot: GlideReport, to file: URL) {
        let ticket: UInt64 = lock.withLock {
            generation &+= 1
            return generation
        }
        queue.async {
            let latest = self.lock.withLock { self.generation }
            guard ticket == latest else { return }
            self.writeOnQueue(snapshot,to:file)
        }
    }

    func saveSync(_ snapshot: GlideReport, to file: URL) {
        lock.withLock { generation &+= 1 }
        queue.sync {
            self.writeOnQueue(snapshot,to:file)
        }
    }

    func clearSync(_ body: @Sendable () throws -> Void) throws {
        lock.withLock { generation &+= 1 }
        try queue.sync {
            self.directoryPrepared = false
            try body()
        }
    }

    func drain() {
        queue.sync {}
    }

    private func writeOnQueue(_ snapshot: GlideReport, to file: URL) {
        do {
            if !directoryPrepared {
                var directory = file.deletingLastPathComponent()
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                var attributes = URLResourceValues()
                attributes.isExcludedFromBackup = true
                try directory.setResourceValues(attributes)
                directoryPrepared = true
            }
            let data = try JSONEncoder().encode(snapshot)
            #if os(iOS)
            try data.write(to:file,options:[.atomic,.completeFileProtection])
            #else
            try data.write(to:file,options:.atomic)
            #endif
        } catch {
            directoryPrepared = false
            // A storage failure must never interrupt phone control.
            print("Glide could not save local diagnostics.")
        }
    }
}
