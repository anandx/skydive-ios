import AVFoundation
import UIKit
import UserNotifications
import CellUse
import DeviceHubClient
import DeviceHubCore
import DeviceHubMedia
import Foundation
@preconcurrency import WebRTC

extension RemoteDisplayFrame {
    var glideGeometry: GlideScreenGeometry? {
        let geometry = GlideScreenGeometry(nativePixels: metadata.pixelSize, orientation: metadata.orientation)
        return geometry.matchesScreenshot(width: image.width, height: image.height) ? geometry : nil
    }
}

// A lease covers Swift queueing, native delivery and any awaited input cleanup.
// Never reuse the lease across calls, even when the phone transport survives.
@MainActor private final class CallInputLease {
    private var sealed = false
    private var pending = 0

    func begin() -> Bool {
        guard !sealed else { return false }
        pending += 1
        return true
    }

    func complete() { pending -= 1 }

    func sealForStop() -> Bool {
        guard !sealed else { return false }
        sealed = true
        return pending == 0
    }
}

private struct IncomingEvent: Sendable {
    // Only a remote close queues a nil marker, behind any terminal events.
    // Queue overflow and local teardown must never manufacture a redial.
    let data: Data?
    let arrival: Double
}

private struct IncomingFeedback: Sendable {
    let feedback: FastFeedback
    let arrival: Double
}

private final class Events: NSObject, RTCDataChannelDelegate {
    private let lock = NSLock()
    private var withdrawnThrough = -Double.infinity
    func acceptsPrompt(_ arrival: Double) -> Bool { lock.withLock { arrival > withdrawnThrough } }

    let stream: AsyncStream<IncomingEvent>
    let feedbackStream: AsyncStream<IncomingFeedback>
    private let sink: AsyncStream<IncomingEvent>.Continuation
    private let feedbackSink: AsyncStream<IncomingFeedback>.Continuation
    override init() {
        (stream,sink) = AsyncStream.makeStream(of:IncomingEvent.self,bufferingPolicy:.bufferingOldest(128))
        (feedbackStream,feedbackSink) = AsyncStream.makeStream(of:IncomingFeedback.self,bufferingPolicy:.bufferingOldest(256))
        super.init()
    }
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .closed { transportLost() }
    }
    func transportLost() {
        sink.yield(IncomingEvent(data:nil,arrival:ProcessInfo.processInfo.systemUptime))
        finish()
    }
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let arrival = ProcessInfo.processInfo.systemUptime
        if let fast = ReplyPipeline.extractFastFeedback(from:buffer.data) {
            if case .ignore = fast { return }
            if case .dropped = feedbackSink.yield(IncomingFeedback(feedback:fast,arrival:arrival)) {
                if case .inkBatch = fast {
                    if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:arrival)) { finish() }
                }
            }
            return
        }
        if OwnerPrompt.withdraws(buffer.data) { lock.withLock { withdrawnThrough = max(withdrawnThrough,arrival) } }
        if case .dropped = sink.yield(IncomingEvent(data:buffer.data,arrival:arrival)) { finish() }
    }
    func finish() {
        lock.withLock { withdrawnThrough = .infinity }
        sink.finish()
        feedbackSink.finish()
    }
}

@MainActor @Observable final class GlideLive {
    let speech = SpokenReplies()
    private static let ssl: Void = { RTCInitializeSSL() }()
    @ObservationIgnored private var capture: SkydiveAudio?
    @ObservationIgnored private var callFactory: RTCPeerConnectionFactory?
    private(set) var active = false
    private(set) var connected = false
    static let actionHintDismissedKey = "SkyPhone.actionHintDismissed"
    static let listeningPrompt = "What would you like to do?"
    @ObservationIgnored private var sessionAttempt: SkyPhoneAnalytics.SessionAttempt?
    @ObservationIgnored private var recordedFirstPhoneAction = false
    private(set) var message = ""
    private(set) var note: SessionNote?
    private(set) var unreadUpdate: SessionNote?

    private(set) var ownerPrompt: OwnerPrompt?
    private var replyToken: UUID?
    private var ownerFence = 0.0

    func answerOwnerPrompt(_ id: UUID, allow: Bool) {
        guard streaming else { return }
        ownerPrompt?.answer(id,allow:allow,at:ProcessInfo.processInfo.systemUptime)
    }

    func answerNotification(_ id: UUID, text: String) {
        guard replyToken == id, id == alertID, leftApp else { return }
        if !sendOwnerReply(text), streaming {
            display(SessionNote(.help,"Reply wasn’t sent. Open SkyPhone to try again."))
        }
    }

    @discardableResult
    func sendOwnerReply(_ text: String) -> Bool {
        guard streaming, micRecovery == nil, !redialing, !checking, ownerPrompt == nil, peerUsable,
              let bytes = OwnerPrompt.typedReply(text),
              channel?.sendData(RTCDataBuffer(data:bytes,isBinary:false)) == true else { return false }
        resetNavigationRetry()
        idle.work(at:ProcessInfo.processInfo.systemUptime)
        clearSessionNotification()
        return true
    }

    private func invalidateOwnerInteraction() {
        ownerPrompt = nil
        clearSessionNotification()
    }

    // Only the ordered command reader calls this. No gesture, launch or typing
    // can pass it until a decision, timeout, withdrawal or session teardown.
    private func askOwner(_ body: [String:Any], arrival: Double) async throws -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard streaming, micRecovery == nil, !redialing, displayCapture?.usable == true, !checking, arrival >= max(ownerFence, acceptingNotesSince),
              let listener = events, listener.acceptsPrompt(arrival),
              let request = OwnerPrompt(body,now:now) else { return false }
        launcher.cancelLaunch()
        cancelContact()
        clearSessionNotification()
        noteExpiry?.cancel()
        note = nil
        idle.work(at:now)
        resetNavigationRetry()
        diagnostics.approvalPresented()
        routineHelp = RoutineHelpHistory()
        ownerPrompt = request
        announceOwnerPrompt(request)
        defer {
            if ownerPrompt?.id == request.id {
                idle.work(at:ProcessInfo.processInfo.systemUptime)
                invalidateOwnerInteraction()
                activity.update(audioReady ? .sharing : .ready)
            }
        }
        while streaming, events === listener, ownerPrompt?.id == request.id,
              listener.acceptsPrompt(arrival), peerUsable,
              ProcessInfo.processInfo.systemUptime < request.deadline {
            if let choice = ownerPrompt?.choice { return choice }
            try await Task.sleep(for:.milliseconds(50))
        }
        return false
    }

    // Includes malformed requests and withdrawals. Discard the batch tail and
    // everything queued while waiting. Even Allow requires a new view.
    private func fenceOwnerInput() {
        launcher.cancelLaunch()
        cancelContact()
        ownerFence = ProcessInfo.processInfo.systemUptime
        transition = UUID()
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        clearObservation()
        frameTime = .distantPast
        if streaming { shareAfter = Date() }
        frameGate.signal()
    }

    private func announceOwnerPrompt(_ prompt: OwnerPrompt) {
        guard leftApp, let hint = SessionNote(.help,"Open SkyPhone to review a request.") else { return }
        let requested = requestIslandAlert(hint,bannerUnavailable:!bannersAvailable || !SessionNotifications.preferred)
        if bannersAvailable && SessionNotifications.preferred {
            deliverNotification(hint,islandRequested:requested,prompt:prompt)
        }
    }

    private var alertID = UUID()

    func markUpdateRead() {
        alertID = UUID()
        unreadUpdate = nil
        activity.setMissedUpdate(false)
    }

    private var recovery = ScreenRecovery()
    private var routineHelp = RoutineHelpHistory()
    private var editBarrier = EditBarrier()
    private var editHint: Task<Void,Never>?

    private func deferEditHint() {
        guard editHint == nil else { return }
        let session = generation
        editHint = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(7)) } catch { return }
            guard !Task.isCancelled, let self, self.generation == session else { return }
            self.editHint = nil
            guard self.streaming, self.peerUsable, !self.checking, !self.paused,
                  self.displayCapture?.usable == true, self.micRecovery == nil,
                  !self.reconnectingPhone, self.ownerPrompt == nil, !self.redialing,
                  self.note == nil || self.note?.kind == .progress else { return }
            self.display(SessionNote(.help,"I couldn’t finish editing. Check the field and try again."))
        }
    }
    private var navigationRetry = NavigationRetry()
    private var handoffRequestedAt: Date?
    private var handoffDelay: Task<Void,Never>?

    private func resetNavigationRetry() {
        navigationRetry = NavigationRetry()
        handoffDelay?.cancel()
        handoffDelay = nil
        handoffRequestedAt = nil
    }

    // Both the fast ink stream and ordinary command batches pass here.
    private func receiveNote(_ reply: SessionNote, arrival: Double) {
        guard !recovery.suppresses(reply,at:arrival) else { return }
        if streaming, peerUsable, ownerPrompt == nil, !checking, !redialing,
           !reconnectingPhone, micRecovery == nil, displayCapture?.usable == true,
           arrival >= max(acceptingNotesSince,ownerFence),
           navigationRetry.deferHandoff(reply,arrival:arrival,now:ProcessInfo.processInfo.systemUptime) {
            // Let the assistant use its new observation. A new action or
            // question supersedes this hint. Never silently stall on failure.
            guard handoffDelay == nil else { return }
            // Publish the next eligible observation even on a static screen.
            // Keep all input, transition and confirmation gates intact.
            handoffRequestedAt = Date()
            handoffDelay = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(3)) } catch { return }
                guard !Task.isCancelled, let self else { return }
                self.resetNavigationRetry()
                guard self.streaming, self.peerUsable,
                      !self.checking, !self.reconnectingPhone, self.ownerPrompt == nil,
                      !self.redialing, self.micRecovery == nil, self.displayCapture?.usable == true,
                      arrival >= max(self.acceptingNotesSince,self.ownerFence) else { return }
                self.display(SessionNote(.help,"The screen changed. Please repeat your request."))
            }
            return
        }
        resetNavigationRetry()
        guard !routineHelp.repeated(reply,now:ProcessInfo.processInfo.systemUptime) else { return }
        display(reply,arrival:arrival)
        ReplyInbox.shared.receive(SavedReply(id:UUID(),date:Date(),note:reply))
    }
    private var lastHelp: (text:String, time:Double)?
    private var lastServerReplyAt = -Double.infinity
    private var noteExpiry: Task<Void,Never>?
    private var acceptingNotesSince = Double.infinity

    private func display(_ next: SessionNote?, arrival: Double? = nil) {
        guard streaming, micRecovery == nil, !redialing, ownerPrompt == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if ReplyPipeline.shouldIgnoreDisplay(
            incoming:next,
            current:note,
            isLocal:arrival == nil,
            sinceLastServerReply:now - lastServerReplyAt
        ) { return }
        if let next, next.kind == .help, arrival == nil {
            if let lastHelp, lastHelp.text == next.text, now - lastHelp.time < 15 { return }
            lastHelp = (next.text,now)
        }
        guard note != next || arrival != nil else { return }
        let start = ProcessInfo.processInfo.systemUptime
        noteExpiry?.cancel()
        note = next
        if next?.kind == .help { diagnostics.helpPresented(remote: arrival != nil) }
        if let next, next.needsAlert, arrival != nil {
            idle.work(at:start)
            lastServerReplyAt = start
            let session = generation
            var mutedByReply = false
            speech.say(next.text) { [weak self, weak track = microphone] muted in
                guard let self, self.generation == session, self.streaming, self.micRecovery == nil, !self.redialing,
                      let track, self.microphone === track else { return }
                if muted {
                    mutedByReply = track.isEnabled
                    track.isEnabled = false
                } else if mutedByReply && !self.needsUnmute {
                    if AVAudioApplication.shared.isInputMuted {
                        self.pauseForMutedInput()
                    } else {
                        track.isEnabled = true
                    }
                }
            }
            if next.kind == .reply { redial.remember(next.text) }
        }
        var islandRequested: Bool?
        if let next, next.showsInLiveActivity {
            let preview = next.preview
            if next.needsAlert {
                // Only flag known delivery failures. ActivityKit doesn't report expansion.
                markUpdateRead()
                let sendingBanner = ReplyPipeline.shouldNotify(next, backgrounded:leftApp,
                    bannersAvailable:bannersAvailable, enabled:SessionNotifications.preferred)
                let expand = ReplyPipeline.shouldExpandActivity(next, backgrounded:leftApp, sendingBanner:sendingBanner)
                let requested = expand && requestIslandAlert(next, bannerUnavailable:!sendingBanner)
                islandRequested = requested
                if !expand { activity.update(.feedback(preview)) }
                if sendingBanner { deliverNotification(next, islandRequested:requested, canReply:arrival != nil) }
            } else {
                activity.update(.feedback(preview))
            }
        } else if next == nil {
            activity.update(audioReady ? .sharing : .ready)
        }
        diagnostics.record(.feedback,.processed,since:start,arrival:arrival,
            notice:next.flatMap { GlideReport.Notice(rawValue:$0.kind.rawValue) } ?? .cleared,
            islandRequested:islandRequested)
        guard let next else { return }
        let lifetime: Int = switch next.kind {
        case .reply: 24
        case .done, .help: 18
        case .progress: 5
        }
        noteExpiry = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(lifetime)) } catch { return }
            self?.display(nil)
        }
    }

    private static let notificationID = "skyphone-session-latest"
    private(set) var bannersAvailable = false
    @ObservationIgnored private var notificationTask: Task<Void,Never>?
    @ObservationIgnored private var permissionTask: Task<Void,Never>?

    private func prepareNotifications() {
        OwnerNotifications.shared.live = self
        permissionTask?.cancel()
        permissionTask = Task { [weak self] in
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard !Task.isCancelled else { return }
            self?.bannersAvailable = SessionNotifications.canShowBanner(settings)
        }
    }

    func returnedToApp() {
        background(false)
        clearSessionNotification()
        prepareNotifications()
    }

    private func clearSessionNotification() {
        replyToken = nil
        alertID = UUID()
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers:[Self.notificationID])
        center.removeDeliveredNotifications(withIdentifiers:[Self.notificationID])
    }

    @discardableResult
    private func requestIslandAlert(_ update: SessionNote, bannerUnavailable: Bool) -> Bool {
        let requested = activity.requestReply(update.preview)
        if ReplyPipeline.shouldBadge(update, backgrounded:leftApp, activityRequested:requested, bannerUnavailable:bannerUnavailable) {
            unreadUpdate = update
            activity.setMissedUpdate(true)
        }
        return requested
    }

    private func deliverNotification(_ update: SessionNote, islandRequested: Bool, prompt: OwnerPrompt? = nil, canReply: Bool = false) {
        let id = alertID
        replyToken = canReply && !touching && !actionInFlight ? id : nil
        let previous = notificationTask
        // Serialize additions so a slow older request can't replace the newest reply.
        notificationTask = Task { [weak self] in
            await previous?.value
            guard let self, self.leftApp, self.alertID == id else { return }
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = SessionActivity.alertTitle(for:update.kind)
            content.body = update.preview.text
            if let prompt {
                // Longer requests need the full in-app review surface.
                if prompt.text.utf8.count <= 160 {
                    content.title = "Allow this step?"
                    content.body = prompt.text
                    content.categoryIdentifier = OwnerNotifications.prompt
                    content.userInfo = ["token":prompt.id.uuidString]
                }
            } else if self.replyToken == id {
                content.categoryIdentifier = OwnerNotifications.reply
                content.userInfo = ["token":id.uuidString]
            }
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            let request = UNNotificationRequest(identifier:Self.notificationID, content:content, trigger:nil)
            do {
                try await center.add(request)
                // The user may have returned or stopped while add was in flight.
                if self.alertID != id {
                    center.removePendingNotificationRequests(withIdentifiers:[Self.notificationID])
                    center.removeDeliveredNotifications(withIdentifiers:[Self.notificationID])
                }
            } catch {
                guard self.leftApp, self.alertID == id, !islandRequested else { return }
                self.requestIslandAlert(update, bannerUnavailable:true)
            }
        }
    }

    private func clearNotes() {
        editHint?.cancel()
        editHint = nil
        resetNavigationRetry()
        invalidateOwnerInteraction()
        recovery = ScreenRecovery()
        routineHelp = RoutineHelpHistory()
        lastHelp = nil
        lastServerReplyAt = -Double.infinity
        acceptingNotesSince = .infinity
        noteExpiry?.cancel()
        noteExpiry = nil
        note = nil
    }
    private(set) var issue: ControlIssue? {
        didSet { activity.setIssue(issue) }
    }
    private(set) var inputs = 0
    @ObservationIgnored private let activity = SessionActivity()
    private var run: Task<Void,Never>?
    private var pump: Task<Void,Never>?
    private var feedbackPump: Task<Void,Never>?
    private var heartbeat: Task<Void,Never>?
    @ObservationIgnored private var micRecovery: MicRecovery?
    @ObservationIgnored private var idle = CallIdle()
    private var audioMonitor: Task<Void,Never>?
    private(set) var audioReady = false
    private(set) var quietInput = false
    private weak var frameModel: ProbeModel?
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var events: Events?
    private var cursor = GlideCursor(width:720,height:1560)
    @ObservationIgnored private var replies: CommandReplies?
    private var callRecovery = CallRecovery()
    private var redial = CallRedial()
    private var redialing = false
    private var signInID: UUID?
    private var receipts: [String:[String:Any]] = [:]
    @ObservationIgnored let diagnostics = GlideDiagnostics()
    @ObservationIgnored private let frameGate = SignalGate()
    @ObservationIgnored private var audioObserver: NSObjectProtocol?
    private var connection = SessionConnection()
    private var failure: GlideReport.End = .connectionFailed
    private var origin = 0.0
    private var frameTime = Date.distantPast
    private var lastAction = Date.distantPast
    private var checking = false
    private var inputLease = CallInputLease()
    private var generation = UUID()
    private var device: DeviceSession?
    private var phoneRecovery = LivePhoneRecovery()
    private var phoneGeneration: UUID?
    var reconnectingPhone: Bool { phoneRecovery.began != nil }
    private var screenGeometry: GlideScreenGeometry?
    private var transitionSource = GlideReport.StaleSource.transition
    private var inputSince = 0.0
    private var inputRevision: UInt64 = 0
    @ObservationIgnored private let launcher = PairedLauncher()
    private var failedLaunches = Set<QuickLaunch>()
    @ObservationIgnored private var displayCapture: LiveDisplayCapture?
    private typealias CaptureFrame = (pixels: CapturedPixels, stamp: Date, geometry: GlideScreenGeometry)
    @ObservationIgnored private var displayCaptureFrame: CaptureFrame?
    @ObservationIgnored private var previousLaunchFrame: CaptureFrame?
    private var displayCaptureRevision: UInt64 = 0
    private var leftApp = false
    private var shareAfter = Date.distantFuture

    private(set) var paused = false
    private(set) var failedInputs = 0
    private var transition = UUID()
    private var microphone: RTCAudioTrack?
    private var contactTimeout: Task<Void,Never>?
    private func paceScreenshots(_ fresh: Bool) {
        let token = skyphone_cellular_link(0, 0)
        if token != 0 { skyphone_stream_frame(token, fresh ? 1 : 0) }
    }

    private var actionInFlight = false {
        didSet { if actionInFlight { paceScreenshots(false) } }
    }
    private var publishedSample = ScreenSample()
    private var dragReference: ScreenSample?
    private var confirmation: ScreenConfirmation?
    private var confirmedAction: Date?
    private var feedback = NavigationFeedback()
    private var rejectedView = RejectedViewRefresh()
    private var contactStart = 0.0
    private var lastMovement = 0.0
    private var touching = false

    private func cancelContact() {
        contactTimeout?.cancel()
        contactTimeout = nil
        dragReference = nil
        guard touching || cursor.dragStart != nil else { return }
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        transition = UUID()
        frameGate.signal()
        let lease = inputLease
        if touching, let device, lease.begin() {
            Task {
                defer { lease.complete() }
                try? await device.command(.releaseAllInput)
            }
        }
        touching = false
    }

    private func resetTouchTimeout() {
        contactTimeout?.cancel()
        contactTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(6)) } catch { return }
            self?.cancelContact()
        }
    }


    private weak var usageAccount: GlideAccount?
    private var armed = false
    var streaming: Bool { connected && armed }

    private(set) var needsUnmute = false

    func setSpokenReplies(_ enabled: Bool) {
        guard enabled != speech.enabled else { return }
        if !enabled {
            speech.setEnabled(false)
            return
        }
        guard streaming, audioReady, ownerPrompt == nil, !redialing, micRecovery == nil,
              AVAudioSession.sharedInstance().category == .playAndRecord else { return }
        speech.setEnabled(true)
        speech.begin()
    }

    func resumeFromButton(_ model: ProbeModel) {
        guard paused else { return }
        if needsUnmute {
            do { try AVAudioApplication.shared.setInputMuted(false) }
            catch { message = "Couldn’t unmute SkyPhone."; return }
        }
        resume(model)
    }

    func resume(_ model: ProbeModel) {
        guard connected, !leftApp, !armed, !model.backgrounded,
              let device, model.session?.id == device.id else { return }
        transition = UUID()
        needsUnmute = false
        if paused { paceScreenshots(false) }
        paused = false
        armed = true
        shareAfter = Date()
        frameTime = .distantPast
        do {
            if !speech.enabled && AVAudioSession.sharedInstance().category == .record { try PhoneMic.activate() }
            else { try Self.activateAudio() }
        } catch { audioFailed(); return }
        microphone?.isEnabled = true
        guard capture?.startCapture() == true else {
            recordInput()
            audioFailed()
            return
        }
        speech.begin()
        idle.work(at:ProcessInfo.processInfo.systemUptime)
        diagnostics.sharing(true)
        acceptingNotesSince = ProcessInfo.processInfo.systemUptime
        issue = nil
        activity.ensureActive()
        activity.update(.ready)
        monitorAudio()
    }

    private func recordInput() {
        guard let capture else { return }
        let session = AVAudioSession.sharedInstance()
        diagnostics.route(muted:AVAudioApplication.shared.isInputMuted,
                          builtIn:session.currentRoute.inputs.contains { $0.portType == .builtInMic },
                          recordingOnly:session.category == .record, signal:capture.hasSignal)
        diagnostics.input(frames:Int(capture.inputFrames), forwarded:Int(capture.deliveredFrames),
                          signal:capture.hasSignal, status:capture.lastStatus)
    }

    // The session remains user-stoppable while we wait for the route. Block
    // both publication and input until a fresh audio monitor proves delivery.
    private func beginMicRecovery() {
        guard streaming else { return }
        invalidateOwnerInteraction()
        speech.finish()
        displayCaptureFrame = nil
        if micRecovery == nil {
            micRecovery = MicRecovery(at:ProcessInfo.processInfo.systemUptime)
        }
        launcher.cancelLaunch()
        cancelContact()
        transition = UUID()
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        clearObservation()
        frameTime = .distantPast
        frameGate.signal()
        acceptingNotesSince = .infinity
        audioMonitor?.cancel()
        audioMonitor = nil
        microphone?.isEnabled = false
        capture?.stopCapture()
        audioReady = false
        quietInput = false
        issue = .interrupted
        message = ControlIssue.interrupted.hint
    }

    private func checkCallHealth() {
        guard streaming else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if speech.playing || ownerPrompt != nil { idle.work(at:now) }
        if idle.expired(at:now,waveform:capture?.waveformSnapshot ?? 0) {
            stop("Session ended after two minutes without activity.")
            return
        }
        guard micRecovery != nil else { return }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            stop("Microphone access was turned off.", .connectionFailed)
            return
        }
        if AVAudioApplication.shared.isInputMuted {
            pauseForMutedInput()
            return
        }
        let step = micRecovery?.step(at:now)
        switch step {
        case .lost:
            audioFailed()
        case .reclaim, .alternate:
            guard let device, frameModel?.session?.id == device.id,
                  channel?.readyState == .open else { return }
            audioMonitor?.cancel()
            microphone?.isEnabled = false
            capture?.stopCapture()
            diagnostics.restartedAudio()
            do {
                if step == .alternate {
                    // Keep the active audio session while another app is visible.
                    if !leftApp { try? AVAudioSession.sharedInstance().setActive(false) }
                    try PhoneMic.activate(alternate:true)
                } else {
                    try Self.activateAudio()
                }
                guard capture?.startCapture() == true else { return }
                microphone?.isEnabled = true
                monitorAudio()
            } catch {
                // Another application still owns the route. Keep the deadline.
            }
        case .wait, nil: break
        }
    }

    private func pauseForMutedInput() {
        pause()
        issue = .muted
        needsUnmute = true
        message = "SkyPhone’s microphone is muted."
    }

    private func monitorAudio() {
        audioMonitor?.cancel()
        audioReady = false
        quietInput = false
        message = "Starting the microphone…"
        guard let pc = peer else { return }
        audioMonitor = Task {
            var health = AudioHealth(now:ProcessInfo.processInfo.systemUptime)
            while !Task.isCancelled && streaming {
                do { try await Task.sleep(for:.milliseconds(audioReady ? 500 : (quietInput ? 400 : 125))) } catch { return }
                guard !Task.isCancelled, streaming, peer === pc else { return }
                let counters: MediaCounters = await withCheckedContinuation { reply in
                    pc.statistics { report in
                        var sample = MediaCounters()
                        for stat in report.statistics.values {
                            sample.include(type:stat.type,values:stat.values)
                        }
                        reply.resume(returning:sample)
                    }
                }
                guard !Task.isCancelled, streaming, peer === pc else { return }
                recordInput()
                if AVAudioApplication.shared.isInputMuted {
                    pauseForMutedInput()
                    return
                }
                diagnostics.media(audio:counters.audioPackets,video:counters.videoPackets,
                                  seconds:counters.sampledSeconds,energy:counters.energy)
                var measured = counters
                measured.rawSignal = capture?.hasSignal
                measured.deliveredFrames = capture?.deliveredFrames
                switch health.update(measured,now:ProcessInfo.processInfo.systemUptime) {
                case .pending: break
                case .flowing:
                    if !audioReady {
                        if let micRecovery {
                            let now = ProcessInfo.processInfo.systemUptime
                            guard !micRecovery.expired(at:now) else { audioFailed(); return }
                            self.micRecovery = nil
                            self.speech.begin()
                            shareAfter = Date()
                            acceptingNotesSince = now
                            issue = nil
                        }
                        diagnostics.firstSound()
                        audioReady = true
                        if note == nil { activity.update(.sharing) }
                        quietInput = false
                        message = Self.listeningPrompt
                    }
                case .quiet:
                    if !quietInput {
                        audioReady = false
                        quietInput = true
                        message = "Try Voice Memos with SkyPhone closed. If that’s silent too, restart your iPhone."
                    }
                case .noVideo:
                    connection.stage = .videoStream
                    stop("Your screen wasn’t sending. Start a new session to retry.", .connectionFailed)
                    return
                case .restart:
                    if audioReady || micRecovery != nil {
                        beginMicRecovery()
                        return
                    }
                    audioReady = false
                    quietInput = false
                    speech.finish()
                    diagnostics.restartedAudio()
                    message = "Reconnecting the microphone…"
                    microphone?.isEnabled = false
                    capture?.stopCapture()
                    do {
                        try await Task.sleep(for:.milliseconds(250))
                        guard !Task.isCancelled, streaming, peer === pc else { return }
                        try AVAudioSession.sharedInstance().setActive(false)
                        // Keep the alternate microphone recovery path, but permit playback
                        // when possible. If the duplex route fails, prefer working capture.
                        if speech.enabled {
                            do { try PhoneMic.activate(alternate:true, playback:true) }
                            catch { try PhoneMic.activate(alternate:true) }
                        } else {
                            try PhoneMic.activate(alternate:true)
                        }
                        microphone?.isEnabled = true
                        var restarted = capture?.startCapture() == true
                        if !restarted && speech.enabled && AVAudioSession.sharedInstance().category == .playAndRecord {
                            try PhoneMic.activate(alternate:true)
                            restarted = capture?.startCapture() == true
                        }
                        guard restarted else {
                            recordInput()
                            audioFailed()
                            return
                        }
                        speech.begin()
                    } catch {
                        guard !Task.isCancelled, streaming, peer === pc else { return }
                        audioFailed()
                        return
                    }
                case .stalled:
                    if audioReady { beginMicRecovery(); return }
                    audioFailed()
                    return
                }
            }
        }
    }

    private func audioFailed() {
        connection.stage = .audioStream
        stop("The microphone stopped sending audio. Start a new session to retry.", .connectionFailed)
    }

    private func clearObservation(_ cause: GlideReport.StaleSource = .transition) {
        transitionSource = cause
        routineHelp = RoutineHelpHistory()
        resetNavigationRetry()
        publishedSample = ScreenSample()
        confirmation = nil
        previousLaunchFrame = nil
        confirmedAction = nil
        feedback = NavigationFeedback()
        rejectedView = RejectedViewRefresh()
        inputSince = .infinity
    }

    func pause() {
        if reconnectingPhone { stop(); return }
        guard streaming else { return }
        speech.finish()
        // Never let a replacement peer resume a paused share.
        if redialing { stop(); return }
        launcher.cancelLaunch()
        transition = UUID()
        cancelContact()
        armed = false
        paused = true
        clearObservation()
        frameGate.signal()
        shareAfter = .distantFuture
        frameTime = .distantPast
        micRecovery = nil
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        microphone?.isEnabled = false
        capture?.stopCapture()
        recordInput()
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        diagnostics.sharing(false)
        clearNotes()
        issue = nil
        activity.update(.paused)
        message = "Your screen and microphone are off."
    }

    func background(_ value: Bool) {
        guard active, leftApp != value else { return }
        paceScreenshots(false)
        cancelContact()
        resetNavigationRetry()
        leftApp = value
        activity.setBackgrounded(value)
        if value, let ownerPrompt { announceOwnerPrompt(ownerPrompt) }
        guard connected else {
            if value { endSharing(.sharingBackgrounded) }
            return
        }
        transition = UUID()
        frameGate.signal()
        frameTime = .distantPast
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        if armed {
            shareAfter = Date()
            transitionSource = .appSwitch
            inputSince = .infinity
        }
    }

    private func endSharing(_ end: GlideReport.End) {
        stop(end.sharingMessage, end)
    }

    func stop(_ reason: String = "Session ended.", _ end: GlideReport.End = .stopped, allowCellularRestart: Bool = false) {
        guard active else { return }
        paceScreenshots(false)
        displayCapture?.close()
        displayCapture = nil
        displayCaptureFrame = nil
        speech.finish()
        launcher.cancelLaunch()
        if let audioObserver { NotificationCenter.default.removeObserver(audioObserver) }
        audioObserver = nil
        cancelContact()
        let idleAtStop = inputLease.sealForStop()
        recordInput()
        capture?.stopCapture()
        clearNotes()
        let failureIssue: ControlIssue? = switch end {
        case .phoneDisconnected: .disconnected
        case .channelClosed, .serviceEnded, .serviceError: .service
        case .confirmation: .confirmation
        default: nil
        }
        clearSessionNotification()
        unreadUpdate = nil
        activity.end(issue:failureIssue)
        issue = nil
        diagnostics.finish(end)
        SkyPhoneAnalytics.endSession(end,attempt:sessionAttempt,connected:connected,firstActionAccepted:recordedFirstPhoneAction,
                                     serviceCode:diagnostics.terminalServiceCode(for:end), metrics:diagnostics.sessionMetrics,
                                     duration:ProcessInfo.processInfo.systemUptime-origin,
                                     trace:end == .connectionFailed ? connection : nil,
                                     ice:peer?.iceConnectionState.rawValue, channel:channel?.readyState.rawValue,
                                     possibleVPNConflict:frameModel?.possibleVPNConflict == true)
        sessionAttempt = nil
        if let usageAccount { diagnostics.measureEnd(usageAccount) }
        needsUnmute = false
        clearObservation()
        let connectedAtStop = connected
        active = false; connected = false; generation = UUID()
        redial = CallRedial()
        redialing = false
        signInID = nil
        armed = false; paused = false
        micRecovery = nil
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        microphone?.isEnabled = false; microphone = nil
        transition = UUID()
        frameGate.signal()
        frameModel?.liveFrameSignal?.finish()
        frameModel?.liveFrameSignal = nil
        if let model = frameModel, let id = device?.id {
            if reconnectingPhone {
                if model.evidence.generation == phoneGeneration { model.disconnectAfterLiveStop() }
            } else if model.session?.id == id {
                let parked = idleAtStop && allowCellularRestart && connectedAtStop && end == .stopped && model.parkCellularLink()
                if !parked { model.disconnectAfterLiveStop() }
            }
        }
        phoneGeneration = nil
        phoneRecovery = LivePhoneRecovery()
        frameModel = nil
        heartbeat?.cancel(); heartbeat = nil
        feedbackPump?.cancel(); feedbackPump = nil
        run?.cancel(); pump?.cancel(); run = nil; pump = nil
        replies?.cancel()
        replies = nil
        events?.finish(); events = nil
        channel?.delegate = nil; channel?.close(); channel = nil
        peer?.close(); peer = nil; device = nil
        callFactory = nil
        capture = nil
        try? AVAudioSession.sharedInstance().setPreferredInput(nil)
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        sharingInterrupted = [.sharingCancelled, .sharingBackgrounded, .sharingStopped].contains(end)
        phoneDisconnected = end == .phoneDisconnected
        sharingTimedOut = [.sharingPickerTimeout, .sharingPanelTimeout, .sharingFirstFrameTimeout].contains(end)
        message = end == .stopped || end == .hangup ? "" : reason
    }

    private(set) var sharingTimedOut = false
    private(set) var phoneDisconnected = false
    private var sharingInterrupted = false

    var reconnectMessage: String? {
        guard !message.isEmpty, !sharingInterrupted, !sharingTimedOut, !phoneDisconnected else { return nil }
        return message
    }

    func clearSharingTimeout() {
        if sharingTimedOut || phoneDisconnected { clearSessionMessage() }
    }

    func clearSessionMessage() {
        if !active {
            message = ""
            sharingTimedOut = false
            sharingInterrupted = false
            phoneDisconnected = false
        }
    }

    func start(_ model: ProbeModel, _ account: GlideAccount, meter: Task<AccountUsage?,Never>, tappedAt: Double, attempt: SkyPhoneAnalytics.SessionAttempt) {
        guard !active, model.readyToStream, let session = model.session,
              let geometry = model.latestFrame?.glideGeometry else {
            attempt.interrupted(.screenUnavailable)
            SkyPhoneAnalytics.gate(.blocked, reason:.screenUnavailable)
            message = "SkyPhone couldn’t read your screen."; return
        }
        prepareNotifications()
        inputLease = CallInputLease()
        phoneGeneration = model.evidence.generation
        phoneRecovery = LivePhoneRecovery()
        sharingInterrupted = false
        phoneDisconnected = false
        active = true; message = "Keep SkyPhone open until you’re connected."; device = session
        frameModel = model
        origin = ProcessInfo.processInfo.systemUptime
        recordedFirstPhoneAction = false
        sessionAttempt = attempt
        SkyPhoneAnalytics.track(.sessionStarted,attempt:attempt)
        failedInputs = 0; frameTime = .distantPast; lastAction = .distantPast
        failedLaunches.removeAll()
        leftApp = false; checking = false; inputs = 0; receipts.removeAll()
        setScreenGeometry(geometry)
        inputSince = 0
        inputRevision = model.inputRevision
        let id = generation
        feedback = NavigationFeedback()
        rejectedView = RejectedViewRefresh()
        editBarrier = EditBarrier()
        diagnostics.start(at:origin,tappedAt:tappedAt)
        usageAccount = account
        signInID = account.signInID
        diagnostics.measureStart(meter)
        let trace = SessionConnection()
        connection = trace
        failure = .connectionFailed
        audioObserver = NotificationCenter.default.addObserver(forName:AVAudioSession.interruptionNotification,
            object:AVAudioSession.sharedInstance(),queue:.main) { [weak self] note in
            guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.diagnostics.interruption()
                if self.redialing { self.stop("Microphone interrupted.", .setupInterrupted); return }
                self.invalidateOwnerInteraction()
                self.beginMicRecovery()
            }
        }
        run = Task {
            do {
                SkyPhoneAnalytics.gate(.microphone)
                guard await AVAudioApplication.requestRecordPermission() else {
                    SkyPhoneAnalytics.gate(.blocked, reason:.microphoneDenied)
                    throw GlideError("Allow microphone access in Settings.")
                }
                SkyPhoneAnalytics.gate(.allowed)
                try Task.checkCancellation()
                do {
                    let displayCapture = LiveDisplayCapture()
                    self.displayCapture = displayCapture
                    let pickerToken = skyphone_cellular_link(0, 0)
                    try await displayCapture.open(foreground: { !model.backgrounded && !self.leftApp }, pickerWaiting: { waiting in
                        guard pickerToken != 0 else { return }
                        let samePhone = self.generation == id && model.session?.id == session.id && model.inputReady
                        skyphone_stream_frame(pickerToken, waiting && samePhone ? 1 : 0)
                    }, deliver: { [weak self, weak model] image, stamp in
                        guard let self, let model, self.generation == id, self.streaming, self.micRecovery == nil, !self.redialing,
                              self.leftApp == model.backgrounded, stamp > self.shareAfter,
                              model.session?.id == self.device?.id, model.inputReady,
                              let png = model.latestFrame, self.valid(png),
                              png.metadata.orientation == .portrait,
                              let geometry = png.glideGeometry,
                              StreamSize.matches(image.size, native: CGSize(width:png.image.width,height:png.image.height)) else { return }
                        let idle = !self.actionInFlight && !self.touching && self.feedback.pending == nil &&
                            self.confirmation == nil && (0...0.15).contains(Date().timeIntervalSince(stamp))
                        self.paceScreenshots(idle)
                        self.previousLaunchFrame = self.confirmation?.kind == .launch &&
                            self.displayCaptureRevision == model.inputRevision ? self.displayCaptureFrame : nil
                        self.displayCaptureRevision = model.inputRevision
                        self.displayCaptureFrame = (image, stamp, geometry)
                        model.liveFrameSignal?.yield(())
                    }, onGap: { [weak self] in
                        guard let self, self.generation == id, self.streaming else { return }
                        if self.redialing { self.stop("Screen sharing interrupted.", .setupInterrupted); return }
                        self.invalidateOwnerInteraction()
                        // Invalidate in-flight renders and queued commands. Only publishing
                        // a fresh verified frame can reopen input. Never replay a gesture.
                        self.launcher.cancelLaunch()
                        self.cancelContact()
                        self.transition = UUID()
                        self.paceScreenshots(false)
                        self.displayCaptureFrame = nil
                        self.clearObservation(.captureGap)
                        self.shareAfter = max(self.shareAfter, Date())
                        self.frameTime = .distantPast
                        self.frameGate.signal()
                    }, fail: { [weak self] reason in
                        guard let self, self.generation == id else { return }
                        self.endSharing(reason)
                    })
                    // The phone connection can expire while the system picker is up.
                    // Allow a transient capture gap, but never inherit another session.
                    let returned = ProcessInfo.processInfo.systemUptime
                    checkPhone: while true {
                        try Task.checkCancellation()
                        guard generation == id else { return }
                        guard !model.backgrounded, !leftApp, UIApplication.shared.applicationState == .active,
                              displayCapture.usable else {
                            endSharing(model.backgrounded || leftApp ? .sharingBackgrounded : .sharingInterrupted)
                            return
                        }
                        switch LivePhoneRecovery.pickerReturn(
                            sameSession: model.session?.id == session.id && model.evidence.generation == phoneGeneration,
                            ready: model.readyToStream,
                            elapsed: ProcessInfo.processInfo.systemUptime - returned) {
                        case .proceed: break checkPhone
                        case .wait: try await Task.sleep(for: .milliseconds(100))
                        case .lost:
                            stop("Phone control disconnected.", .phoneDisconnected)
                            return
                        }
                    }
                }
                try await runCall(model,account,trace)
            } catch {
                guard generation == id else { return }
                connection.record(error)
                if connection.answerTimedOut {
                    stop("ChatGPT took too long to respond. Your pairing is saved. Tap Start sharing to try again.", failure)
                } else if let proxyError = error as? TrojanFailure {
                    stop(proxyError.localizedDescription, failure)
                } else if ChatGPTReachability.isNetworkFailure(error) {
                    stop("Couldn’t reach ChatGPT. Check your connection. SkyPhone’s local VPN may replace another VPN. Try a network where ChatGPT works without one.", failure)
                } else { stop(error.localizedDescription, failure) }
            }
        }
    }

    private static func activateAudio() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker,.allowBluetoothHFP,.mixWithOthers])
        try? audio.setPreferredSampleRate(48000)
        try? audio.setPreferredIOBufferDuration(0.01)
        try? audio.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try audio.setActive(true)
    }

    private var peerUsable: Bool {
        channel?.readyState == .open && peer?.iceConnectionState != .failed
    }

    private func canRedial(_ model: ProbeModel, _ account: GlideAccount) -> Bool {
        active && streaming && !reconnectingPhone && !checking && !paused && callRecovery.consecutive == 0 && account.signedIn &&
        ownerPrompt == nil && micRecovery == nil && displayCapture?.usable == true &&
        account.signInID == signInID && !account.skydiveAccessDenied && !account.requiresAccessRecheck &&
        AVAudioApplication.shared.recordPermission == .granted && !AVAudioApplication.shared.isInputMuted &&
        device != nil && model.session?.id == device?.id && model.latestFrame.map(valid) == true
    }

    private func invalidatePeerInput() {
        paceScreenshots(false)
        launcher.cancelLaunch()
        cancelContact()
        transition = UUID()
        cursor = GlideCursor(width:cursor.width,height:cursor.height)
        clearObservation()
        frameTime = .distantPast
        frameGate.signal()
        replies?.cancel()
        replies = nil
    }

    private func retirePeer(_ model: ProbeModel) {
        invalidatePeerInput()
        clearNotes()
        issue = nil
        heartbeat?.cancel(); heartbeat = nil
        feedbackPump?.cancel(); feedbackPump = nil
        pump?.cancel(); pump = nil
        // Keep the finished signal installed until replacement, so the
        // local capture loop never falls back to development sampling.
        model.liveFrameSignal?.finish()
        audioMonitor?.cancel(); audioMonitor = nil; audioReady = false
        capture?.detachPeer()
        microphone?.isEnabled = false; microphone = nil
        events?.finish(); events = nil
        channel?.delegate = nil; channel?.close(); channel = nil
        peer?.close(); peer = nil
    }

    private func runCall(_ model: ProbeModel, _ account: GlideAccount, _ trace: SessionConnection) async throws {
        var attempt = trace
        while true {
            do {
                try await connect(model,account,attempt)
            } catch {
                // Never replay a session POST that may have reached ChatGPT.
                guard redialing, attempt.stage == .realtimeRequest, attempt.requestCount == 1,
                      CallRedial.beforeDelivery(error) else { throw error }
            }
            try Task.checkCancellation()
            guard let delay = redial.nextDelay(now:ProcessInfo.processInfo.systemUptime,
                accepted:callRecovery.accepted,allowed:canRedial(model,account)) else {
                stop("Live channel closed.", .channelClosed)
                return
            }
            redialing = true
            speech.finish()
            retirePeer(model)
            heartbeat = Task {
                while !Task.isCancelled && redialing {
                    guard canRedial(model,account) else {
                        stop("Sharing was interrupted.", .channelClosed)
                        return
                    }
                    do { try await Task.sleep(for:.milliseconds(150)) } catch { return }
                }
            }
            message = "Reconnecting to ChatGPT…"
            activity.update(.ready)
            try await Task.sleep(for:delay)
            try Task.checkCancellation()
            guard canRedial(model,account) else {
                stop("Live channel closed.", .channelClosed)
                return
            }
            attempt = SessionConnection()
            connection = attempt
            failure = .connectionFailed
        }
    }

    private func connect(_ model: ProbeModel, _ account: GlideAccount, _ trace: SessionConnection) async throws {
        let lease = inputLease
        if !redialing {
            trace.stage = .audioSession
            try Self.activateAudio()
        }
        trace.stage = .peerCreation
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        _ = Self.ssl
        let io = capture ?? SkydiveAudio()
        capture = io
        let factory = callFactory ?? RTCPeerConnectionFactory(encoderFactory:RTCDefaultVideoEncoderFactory(),
            decoderFactory:RTCDefaultVideoDecoderFactory(),audioDevice:io)
        callFactory = factory
        let constraints = RTCMediaConstraints(mandatoryConstraints:nil,optionalConstraints:nil)
        guard let pc = factory.peerConnection(with:config,constraints:constraints,delegate:nil) else {
            throw GlideError("WebRTC could not start.")
        }
        peer = pc
        trace.stage = .mediaTracks
        let mic = factory.audioTrack(withTrackId:"mic")
        let source = factory.videoSource(forScreenCast:true)
        let capturer = RTCVideoCapturer(delegate:source)
        let video = factory.videoTrack(with:source,trackId:"screen")
        let send = RTCRtpTransceiverInit()
        send.direction = .sendOnly
        mic.isEnabled = false
        microphone = mic
        guard pc.add(mic,streamIds:["glide"]) != nil else { throw GlideError("Microphone track unavailable.") }
        guard let screen = pc.addTransceiver(with:video,init:send) else { throw GlideError("Screen track unavailable.") }
        let dc = RTCDataChannelConfiguration()
        dc.isNegotiated = true; dc.channelId = 0; dc.isOrdered = true
        trace.stage = .dataChannel
        guard let data = pc.dataChannel(forLabel:"",configuration:dc) else { throw GlideError("No command channel.") }
        let listener = Events()
        events = listener; channel = data; data.delegate = listener
        trace.stage = .offer
        let offer = try await pc.offer(for:constraints)
        try Task.checkCancellation()
        trace.stage = .localDescription
        try await pc.setLocalDescription(offer)
        trace.stage = .iceGathering
        for _ in 0..<150 where pc.iceGatheringState != .complete { try await Task.sleep(for:.milliseconds(20)) }
        try Task.checkCancellation()
        guard !redialing || canRedial(model,account) else { throw GlideError("Sharing was interrupted.") }
        let launchState = GlideReport.LaunchState(native:skyphone_launch_state(),inputReady:model.inputReady)
        diagnostics.launchCapability(launchState)
        let answer = try await account.answer(pc.localDescription?.sdp ?? offer.sdp,width:cursor.width,height:cursor.height,
            pairedLaunchAvailable:launchState == .registered,trace:trace,redialContext:redialing ? redial.context : nil)
        try Task.checkCancellation()
        trace.stage = .remoteDescription
        try await pc.setRemoteDescription(RTCSessionDescription(type:.answer,sdp:answer))
        trace.stage = .channelOpen
        for _ in 0..<750 where data.readyState != .open { try await Task.sleep(for:.milliseconds(20)) }
        try Task.checkCancellation()
        guard data.readyState == .open else { throw GlideError("Could not open SkyPhone’s command channel.") }
        let parameters = screen.sender.parameters
        parameters.degradationPreference = NSNumber(value:RTCDegradationPreference.maintainResolution.rawValue)
        screen.sender.parameters = parameters
        activity.setBackgrounded(leftApp)
        guard !redialing || canRedial(model,account) else { throw GlideError("Sharing was interrupted.") }
        if !redialing { activity.start() }
        model.clearVPNWarning()
        callRecovery = CallRecovery()
        replies = CommandReplies(send: { [weak self] results in
            guard let self, self.active, self.channel === data else { return false }
            let id = UUID().uuidString
            let reply: [String:Any] = ["type":"computer.command.results", "event_id":id,
                                       "results":results, "held_modifiers":[String]()]
            guard let bytes = try? JSONSerialization.data(withJSONObject:reply),
                  self.channel?.sendData(RTCDataBuffer(data:bytes,isBinary:false)) == true else { return false }
            self.diagnostics.sentReply(id:id,at:ProcessInfo.processInfo.systemUptime)
            return true
        }, failed: { [weak self] in
            guard let self, self.channel === data, self.peerUsable else { return }
            self.stop("Could not acknowledge command.", .replyFailed)
        })
        redial.connected(at:ProcessInfo.processInfo.systemUptime)
        if redialing {
            // The previous peer may have torn down the audio unit. Keep the
            // approved display stream, but fence commands until the replacement
            // peer has both fresh microphone frames and outgoing audio packets.
            heartbeat?.cancel()
            redialing = false
            let attached = io.attachPeer()
            micRecovery = MicRecovery(at:ProcessInfo.processInfo.systemUptime, reclaimImmediately:!attached)
            if attached {
                mic.isEnabled = true
                monitorAudio()
            } else {
                message = "Reconnecting the microphone…"
            }
        } else {
            diagnostics.connected()
            connected = true
            SkyPhoneAnalytics.trackSessionMilestone(.sessionConnected,elapsed:ProcessInfo.processInfo.systemUptime-origin,attempt:sessionAttempt,trace:trace)
            resume(model)
        }
        try Task.checkCancellation()
        var renderer = SkydiveRenderer(width:cursor.width,height:cursor.height)
        let (signals,signal) = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingNewest(1))
        model.liveFrameSignal = signal
        // Also check for disconnection or a stalled stream without new frames.
        // Wake faster while waiting for a post-action screenshot so responses arrive sooner.
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                self?.checkCallHealth()
                // While explicitly paused, input is sealed. Keep the bounded
                // orientation check without full-rate local screenshot polling.
                if let self, self.paused, let device = self.device,
                   model.session?.id == device.id, !self.actionInFlight {
                    self.paceScreenshots(true)
                }
                signal.yield(())
                let fast = self.map { $0.feedback.pending != nil || Date() <= $0.shareAfter } ?? false
                do { try await Task.sleep(for:fast ? .milliseconds(50) : .milliseconds(150),clock:.continuous) } catch { return }
            }
        }
        let publishingGeneration = generation
        pump = Task {
            var processed = Date.distantPast
            var sampled = Date.distantPast
            var pacing = ScreenPacing()
            var wait = ControlWait()
            for await _ in signals {
                guard !Task.isCancelled else { return }
                if data.readyState == .open && (reconnectingPhone || model.session?.id != device?.id) {
                    guard recoverPhone(model, account:account) else {
                        if let began = phoneRecovery.began {
                            SkyPhoneAnalytics.phoneRecovery("ended",attempt:phoneRecovery.attempts,
                                elapsed:ProcessInfo.processInfo.systemUptime - began)
                        }
                        stop("Phone control disconnected. Tap Start sharing to retry.", .phoneDisconnected)
                        return
                    }
                    guard model.session?.id == device?.id else { continue }
                }
                let frame = model.latestFrame
                let capture: (pixels: CapturedPixels, stamp: Date)?
                guard let displayCapture, displayCapture.usable else { continue }
                // A screenshot already in flight when a stream update arrives
                // must not supersede it. Allow the next independent screenshot
                // as evidence on a settled screen, never re-date an idle frame.
                if let current = displayCaptureFrame, displayCaptureRevision == model.inputRevision,
                   let png = frame, valid(png), current.geometry == screenGeometry,
                   GlideControlState.captureIsFresh(current.stamp,now:Date()),
                   current.stamp > shareAfter, model.previousFrameTime <= current.stamp {
                    capture = (current.pixels,current.stamp)
                } else {
                    capture = nil
                }
                let newGeometry = frame.flatMap { isFresh($0) ? $0.glideGeometry : nil }
                let geometryChanged = newGeometry.map { $0 != screenGeometry } ?? false
                if inputRevision != model.inputRevision || geometryChanged {
                    paceScreenshots(false)
                    cancelContact()
                    inputRevision = model.inputRevision
                    transitionSource = geometryChanged ? .geometry : .inputRevision
                    transition = UUID()
                    inputSince = .infinity
                    frameTime = .distantPast
                    if !geometryChanged, feedback.pending != nil, confirmation != nil {
                        // A missed capture suspends input. Keep only the baseline
                        // for the completed gesture, never its touch or queued input.
                        publishedSample = ScreenSample()
                        confirmation?.captureInterrupted()
                    } else {
                        clearObservation(transitionSource)
                    }
                    pacing = ScreenPacing()
                    if let newGeometry { setScreenGeometry(newGeometry) }
                    else { cursor = GlideCursor(width:cursor.width,height:cursor.height) }
                    renderer = SkydiveRenderer(width:cursor.width,height:cursor.height)
                    frameGate.signal()
                }
                let state = GlideControlState.evaluate(
                    sameDevice: device != nil && model.session?.id == device?.id,
                    channelOpen: peerUsable,
                    background: streaming && micRecovery == nil && leftApp == model.backgrounded && Date() > shareAfter,
                    inputReady: model.inputReady,
                    freshFrame: frame.map { valid($0) && (capture?.stamp ?? $0.metadata.receivedAt) > shareAfter } ?? false)
                // A stationary SCK stream need not produce another complete
                // frame. Use the ordinary bounded native lease on pump ticks
                // only while both independently verified views are recent.
                if !paused, !reconnectingPhone, !redialing, !checking, ownerPrompt == nil,
                   let frame, frame.metadata.orientation == .portrait,
                   let last = displayCaptureFrame, displayCaptureRevision == inputRevision,
                   last.geometry == screenGeometry, last.stamp > shareAfter,
                   state.canDeferScreenshot(published:frameTime,local:frame.metadata.receivedAt,
                                  after:max(lastAction,shareAfter),
                                  busy:actionInFlight || touching || feedback.pending != nil ||
                                      confirmation != nil || handoffRequestedAt != nil,now:Date()) {
                    paceScreenshots(true)
                }
                if streaming && micRecovery == nil && leftApp == model.backgrounded && Date() > shareAfter {
                    let reason: ControlIssue?
                    if quietInput { reason = .silent }
                    else if checking { reason = .safety }
                    else if !model.inputReady { reason = .touch }
                    else if state == .paused { reason = .screen }
                    else { reason = nil }
                    let currentIssue = wait.update(reason,now:ProcessInfo.processInfo.systemUptime)
                    if currentIssue != issue { issue = currentIssue }
                } else { wait = ControlWait() }
                // App transitions and pending feedback aren't capture stalls.
                diagnostics.tick(unavailable:state == .paused && streaming && Date() > shareAfter &&
                                 leftApp == model.backgrounded && (frame == nil || frame.map(valid) == false))
                switch state {
                case .disconnected:
                    guard device != nil, model.session?.id == device?.id else {
                        stop("Phone control disconnected.", .phoneDisconnected)
                        return
                    }
                    // Let the ordered stream consume terminal events before
                    // deciding whether the remote close permits a new call.
                    invalidatePeerInput()
                    if pc.iceConnectionState == .failed { listener.transportLost() }
                    do { try await Task.sleep(for:.seconds(2)) } catch { return }
                    if channel === data { stop("Live channel closed.", .channelClosed) }
                    return
                case .paused:
                    // A late frame must not erase the cursor between down and up.
                    if !model.inputReady || (frame != nil && frame?.glideGeometry == nil) {
                        cancelContact()
                        if frameTime != .distantPast {
                            transition = UUID()
                            frameGate.signal()
                            cursor = GlideCursor(width:cursor.width,height:cursor.height)
                        }
                    }
                    frameTime = .distantPast
                case .ready:
                    guard let f = frame else { continue }
                    let stamp = capture?.stamp ?? f.metadata.receivedAt
                    guard stamp > processed else { continue }
                    let prior = sampled
                    guard stamp > sampled else { continue }
                    sampled = stamp
                    // Exclude the screenshot already in flight at a sharing boundary.
                    guard prior > shareAfter || feedback.pending != nil else { continue }
                    guard !actionInFlight, feedback.canSample(previous:prior,frame:stamp) else { continue }
                    let urgent = feedback.pending != nil || touching || frameTime <= max(lastAction,shareAfter)
                    guard pacing.shouldRender(stamp,urgent:urgent) else { continue }
                    let started = ProcessInfo.processInfo.systemUptime
                    let before = transition
                    // Always submit the first new frame after input, during a drag,
                    // or refresh a still screen after 250 ms of recent activity.
                    let refresh = handoffRequestedAt.map { stamp > $0 } ?? false
                    let compare = !refresh && feedback.pending == nil && !touching && frameTime > max(lastAction,shareAfter)
                        && stamp.timeIntervalSince(frameTime) < (stamp.timeIntervalSince(lastAction) < 2 ? 0.25 : 1)
                    let pending = feedback.pending
                    let streamFrame = capture != nil
                    // Keep the last pair when the stream goes idle immediately after
                    // an animation. Never synthesize a frame from an idle notification.
                    var extra: (CaptureFrame, ScreenSample)?
                    if streamFrame, let previous = previousLaunchFrame, validCapture(previous),
                       model.previousFrameTime <= previous.stamp,
                       confirmation?.canCompareLaunchFrame(previous.stamp,after:prior,
                           boundary:max(shareAfter,lastAction),before:stamp) == true,
                       let prepared = await renderer.prepareCapture(previous.pixels,time:previous.stamp,compareWith:nil,tapTarget:nil,reference:nil) {
                        extra = (previous,prepared.sample)
                    }
                    let result = await renderer.prepareCapture(capture?.pixels ?? .ready(f.image),time:stamp,compareWith:compare ? frameTime : nil,
                                                        tapTarget:feedback.target,reference:frameTime)
                    guard !Task.isCancelled, generation == publishingGeneration, before == transition, streaming,
                          leftApp == model.backgrounded, stamp > shareAfter,
                          model.inputReady, model.session?.id == device?.id,
                          data.readyState == .open, valid(f), GlideControlState.captureIsFresh(stamp,now:Date()),
                          model.latestFrame.map(valid) == true else { continue }
                    guard !actionInFlight, pending == feedback.pending, stamp > lastAction, let result else { continue }
                    pacing.rendered(duplicate:result.duplicate)
                    if pending != nil {
                        if let (previous,sample) = extra, validCapture(previous),
                           model.previousFrameTime <= previous.stamp,
                           previous.stamp > max(shareAfter,lastAction) {
                            _ = confirmation?.accepts(sample,at:previous.stamp,background:leftApp)
                            diagnostics.launchComparison()
                        }
                        let accepted = confirmation?.accepts(result.sample,at:stamp,switchChanged:result.switchChanged,background:leftApp) == true
                        if let gate = confirmation, gate.kind == .launch {
                            diagnostics.launchObservation(stream:streamFrame,unchanged:gate.unchanged,
                                                          delay:stamp.timeIntervalSince(lastAction))
                        }
                        if !accepted || !feedback.ready(previous:prior,frame:stamp,switchChanged:result.switchChanged) {
                            processed = stamp
                            diagnostics.render(since:started,skipped:true,moving:true)
                            continue
                        }
                    }
                    if result.duplicate && frameTime > lastAction && !touching {
                        processed = stamp
                        diagnostics.render(since:started,skipped:true)
                        continue
                    }
                    let pixel = result.buffer
                    processed = stamp
                    diagnostics.render(since:started,skipped:false)
                    publishedSample = result.sample
                    let rtc = RTCVideoFrame(buffer:RTCCVPixelBuffer(pixelBuffer:pixel),rotation:._0,
                        timeStampNs:Int64(ProcessInfo.processInfo.systemUptime*1e9))
                    source.capturer(capturer,didCapture:rtc)
                    sessionAttempt?.framePublished(elapsed:ProcessInfo.processInfo.systemUptime-origin)
                    replies?.releaseReceipts()
                    if let lift = feedback.pending {
                        confirmedAction = lift
                        confirmation = nil
                        feedback.published(at:ProcessInfo.processInfo.systemUptime)
                    }
                    if let requested = handoffRequestedAt, stamp > requested { handoffRequestedAt = nil }
                    frameTime = stamp
                    if let elapsed = phoneRecovery.published(at:ProcessInfo.processInfo.systemUptime) {
                        SkyPhoneAnalytics.phoneRecovery("fresh_frame",attempt:phoneRecovery.attempts,elapsed:elapsed)
                        issue = nil
                    }
                    if inputSince == .infinity {
                        inputSince = ProcessInfo.processInfo.systemUptime
                        if let delay = rejectedView.published(at:inputSince) {
                            diagnostics.refreshedView(after:delay)
                        }
                    }
                    frameGate.signal()
                    diagnostics.frame(age:-frameTime.timeIntervalSinceNow,
                                      launchState:.init(native:skyphone_launch_state(),inputReady:model.inputReady))
                }
            }
        }
        feedbackPump = Task(priority:.userInitiated) { [weak self] in
            for await item in listener.feedbackStream {
                guard !Task.isCancelled, let self else { return }
                self.receiveFastFeedback(item.feedback,arrival:item.arrival)
            }
        }
        for await bytes in listener.stream {
            try Task.checkCancellation()
            guard let payload = bytes.data else { return }
            guard lease === inputLease, lease.begin() else { throw CancellationError() }
            defer { lease.complete() }
            try await receive(payload,model,arrival:bytes.arrival)
        }
        try Task.checkCancellation()
        stop("Channel closed.", .channelClosed)
    }

    private func receiveFastFeedback(_ feedback: FastFeedback, arrival: Double) {
        guard active else { return }
        switch feedback {
        case .ignore: return
        case .label(let progress):
            if !checking, arrival >= acceptingNotesSince { display(progress,arrival:arrival) }
        case .inkBatch(let commands):
            diagnostics.batch()
            var batchReply: SessionNote?
            func flushReply() {
                guard let reply = batchReply else { return }
                batchReply = nil
                receiveNote(reply,arrival:arrival)
            }
            defer { flushReply() }
            let allowed = streaming && arrival >= acceptingNotesSince
            for (index,cmd) in commands.enumerated() {
                if let result = receipts[cmd.id] { replies?.append(result); continue }
                let began = ProcessInfo.processInfo.systemUptime
                let handled = allowed && (cmd.note != nil || cmd.isClear)
                if handled {
                    if let reply = cmd.note {
                        if reply.kind == .done {
                            // Suppress routine action confirmations; acknowledge silently.
                        } else {
                            if let prior = batchReply, reply.kind == .reply {
                                batchReply = prior.appending(reply)
                            } else {
                                flushReply()
                                batchReply = reply
                            }
                            if !ReplyPipeline.nextInkCommandCoalesces(in:commands,after:index,receipts:receipts,allowed:allowed) {
                                flushReply()
                            }
                        }
                    } else if ReplyPipeline.shouldClearNote(note) {
                        display(nil)
                    }
                }
                if !handled { diagnostics.record(.feedback,allowed ? .unsupported : .paused,since:began,arrival:arrival) }
                var result: [String:Any] = ["command_id":cmd.id,"status":handled ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !handled { result["code"] = "execution_failed" }
                receipts[cmd.id] = result
                replies?.append(result)
            }
            flushReply()
        }
    }

    private func setScreenGeometry(_ geometry: GlideScreenGeometry) {
        screenGeometry = geometry
        let pixels = geometry.displayedPixels
        cursor = GlideCursor(width:720,height:2 * Int((360 * Double(pixels.height) / Double(pixels.width)).rounded()))
    }

    // The pump owns recovery. Its heartbeat continues when both PNG and HID
    // disappear. Stop cancels the pump and any open it initiated.
    private func recoverPhone(_ model: ProbeModel, account: GlideAccount) -> Bool {
        guard let previous = device else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        if !reconnectingPhone {
            guard model.session == nil, model.lastFailure?.retryability == .automatic else { return false }
            phoneRecovery.begin(now:now)
            launcher.cancelLaunch()
            cancelContact()
            transition = UUID()
            clearObservation()
            displayCaptureFrame = nil
            frameTime = .distantPast
            frameGate.signal()
            issue = .touch
        }
        let phone = previous.device
        let authorized = streaming && !checking && !redialing && micRecovery == nil &&
            ownerPrompt == nil && account.signInID == signInID && account.signedIn && !account.skydiveAccessDenied &&
            !account.needsAccessDecision && !account.requiresAccessRecheck &&
            AVAudioApplication.shared.recordPermission == .granted && !AVAudioApplication.shared.isInputMuted &&
            UIApplication.shared.isProtectedDataAvailable && peer?.iceConnectionState != .failed &&
            displayCapture?.usable == true && channel?.readyState == .open &&
            UserDefaults.standard.string(forKey:"glide.lastPhone") == phone.id.rawValue &&
            model.evidence.generation == phoneGeneration
        let reachable = model.discoveryActive && model.devices.contains {
            $0.id == phone.id && $0.reachability == .reachable
        }
        switch phoneRecovery.step(now:now, authorized:authorized, busy:model.closing || model.connecting,
                                  retryable:model.lastFailure?.retryability == .automatic,
                                  connected:model.session != nil, reachable:reachable && model.canStart,
                                  routeDisconnected:!model.localConnection.usingExistingRoute &&
                                      model.localConnection.status == .disconnected) {
        case .end: return false
        case .wait: break
        case .connect:
            // Use the existing resolver and authenticated pairing only. No
            // setup flow, VPN switch, alternate phone or sharing prompt.
            model.connect(to:phone)
            guard model.connecting else { return false }
            phoneGeneration = model.evidence.generation
            SkyPhoneAnalytics.phoneRecovery("attempt",attempt:phoneRecovery.attempts,
                                            elapsed:now - (phoneRecovery.began ?? now))
        case .adopt:
            guard let replacement = model.session, replacement.device.id == phone.id else { return false }
            if replacement.id != previous.id {
                device = replacement
                shareAfter = Date()
                displayCaptureFrame = nil
                frameGate.signal()
            }
        }
        return true
    }

    private func isFresh(_ frame: RemoteDisplayFrame) -> Bool {
        GlideControlState.captureIsFresh(frame.metadata.receivedAt,now:Date())
    }

    private func validCapture(_ frame: CaptureFrame) -> Bool {
        displayCapture?.usable == true && frameModel?.inputRevision == inputRevision &&
            frame.geometry == screenGeometry && GlideControlState.captureIsFresh(frame.stamp,now:Date())
    }

    private func valid(_ frame: RemoteDisplayFrame) -> Bool {
        guard displayCapture?.usable == true, frameModel?.inputRevision == inputRevision,
              let geometry = frame.glideGeometry else { return false }
        return geometry == screenGeometry && isFresh(frame)
    }

    private func receive(_ bytes: Data, _ model: ProbeModel, arrival: Double) async throws {
        failure = .invalidEvent
        guard let event = try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else { return }
        if let progress = SessionNote.label(event) {
            if !checking, arrival >= acceptingNotesSince { display(progress,arrival:arrival) }
            return
        }
        switch event["type"] as? String {
        case "computer.safety.started": resetNavigationRetry(); cancelContact(); checking = true; return
        case "computer.safety.finished":
            guard event["outcome"] as? String != "blocked" else { failure = .safetyBlocked; throw GlideError("OpenAI blocked the action.") }
            checking = false; return
        case "error":
            diagnostics.serviceError(event,arrival:arrival)
            if callRecovery.recover(event, checkingSafety: checking) {
                // Keep receipts. An error is never permission to replay an action.
                launcher.cancelLaunch()
                cancelContact()
                transition = UUID()
                cursor = GlideCursor(width:cursor.width,height:cursor.height)
                clearObservation()
                frameTime = .distantPast
                if streaming { shareAfter = Date() }
                frameGate.signal()
                return
            }
            failure = .serviceError
            throw GlideError(diagnostics.lastServiceCode.message(afterAction:recordedFirstPhoneAction))
        case "computer.confirm.cancel", "computer.stop": fenceOwnerInput(); return
        case "session.created":
            callRecovery.accepted = true; return
        case "session.closed", "closed":
            failure = .serviceEnded
            throw GlideError("SkyPhone ended the session.")
        case "computer.commands":
            callRecovery.accepted = true
            diagnostics.batch()
        default: return
        }
        let updates = (event["updates"] as? [[String:Any]] ?? []).filter { $0["op"] as? String == "ready" }
        if !peerUsable {
            // Drain the old queue without running commands. Never redial
            // past a hangup or unresolved request for permission.
            for item in updates {
                let body = item["command"] as? [String:Any]
                switch body?["type"] as? String {
                case "computer.hangup": stop("Voice assistant ended the call.", .hangup); return
                case "computer.confirm": stop("Confirmation interrupted.", .confirmation); return
                default: break
                }
            }
            return
        }
        if !updates.isEmpty { paceScreenshots(false) }
        var countedMiss = false
        var batchReply: SessionNote?
        func flushReply() {
            guard let reply = batchReply else { return }
            batchReply = nil
            receiveNote(reply,arrival:arrival)
        }
        defer { flushReply() }
        for (index,item) in updates.enumerated() {
            try Task.checkCancellation()
            guard let id = item["command_id"] as? String, !id.isEmpty,
                  let body = item["command"] as? [String:Any] else { throw GlideError("Invalid command.") }
            if let result = receipts[id] { replies?.append(result); continue }
            let kind = body["type"] as? String
            if kind != "computer.ink" { flushReply() }
            let began = ProcessInfo.processInfo.systemUptime
            let launch = QuickLaunch.parse(body)
            let actionKind: GlideReport.Kind
            if launch != nil { actionKind = .launch }
            else { actionKind = GlideCursor.requestsHome(body) ? .home : .init(command:kind) }
            // Text replies never enter the touch or keyboard decoder.
            if kind == "computer.ink" || kind == "computer.annotations.clear" {
                let reply = SessionNote.ink(body)
                let allowed = streaming && arrival >= acceptingNotesSince
                let handled = allowed && (reply != nil || kind == "computer.annotations.clear")
                if handled {
                    if let reply {
                        if reply.kind == .done {
                            // Suppress routine action confirmations; acknowledge silently.
                        } else {
                            if let prior = batchReply, reply.kind == .reply {
                                batchReply = prior.appending(reply)
                            } else {
                                flushReply()
                                batchReply = reply
                            }
                            if !ReplyPipeline.nextInkCoalesces(in:updates,after:index,receipts:receipts,allowed:allowed) {
                                flushReply()
                            }
                        }
                    } else if ReplyPipeline.shouldClearNote(note) { display(nil) }
                }
                if !handled { diagnostics.record(.feedback,allowed ? .unsupported : .paused,since:began,arrival:arrival) }
                var result: [String:Any] = ["command_id":id,"status":handled ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !handled { result["code"] = "execution_failed" }
                receipts[id] = result
                replies?.append(result)
                continue
            }
            if kind == "computer.confirm" || kind == "computer.confirm.cancel" {
                let accepted: Bool
                if kind == "computer.confirm" {
                    accepted = try await askOwner(body,arrival:arrival)
                    guard peerUsable else { stop("Confirmation interrupted.", .confirmation); return }
                    try Task.checkCancellation()
                } else { accepted = true }
                fenceOwnerInput()
                var result: [String:Any] = ["command_id":id, "status":accepted ? "succeeded" : "failed",
                    "timestamp":Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)]
                if !accepted { result["code"] = "execution_failed" }
                receipts[id] = result
                replies?.append(result)
                continue
            }
            if kind == "computer.hangup" {
                diagnostics.record(actionKind,.ended,since:began)
                stop("Voice assistant ended the call.", .hangup); return
            }
            var linkPath: GlideReport.LinkPath?
            var pickupMs: Int?
            var serviceMs: Int?
            var unconfirmed = false
            var scrollStep: GlideReport.Scroll?
            var screenDelay: TimeInterval?
            var tapPoint: CGPoint?
            var tapped = false
            var navigated = false
            var verticalScroll = false
            var awaitView = false
            var staleSource: GlideReport.StaleSource?
            var issue: GlideReport.Result = .paused
            let before = inputs
            var receipt: [String:Any] = ["command_id":id,"status":"succeeded"]
            do {
                // Revoke the prior inline answer before allowing automation to
                // interact with Notification Center.
                if replyToken != nil && !["computer.wait","computer.sleep","computer.inspect"].contains(kind) {
                    clearSessionNotification()
                }
                let current = transition
                let foregroundHome = actionKind == .home && !leftApp
                guard streaming, micRecovery == nil, peerUsable, leftApp == model.backgrounded,
                      launch != nil || GlideCursor.permitsCommand(body, outsideApp:leftApp) else { throw GlideError("Screen control paused.") }
                guard arrival >= max(inputSince,ownerFence), feedback.accepts(arrival:arrival,kind:kind) else {
                    issue = .oldView
                    staleSource = arrival < ownerFence ? .owner : (arrival < inputSince ? transitionSource : .navigation)
                    // Use the existing sharing boundary to exclude in-flight screenshots,
                    // force even an unchanged image through the renderer, and reject
                    // queued input until publication. Never retry the rejected action.
                    if arrival >= ownerFence, inputSince.isFinite, !checking, !reconnectingPhone,
                       feedback.pending == nil, !touching, ownerPrompt == nil,
                       rejectedView.request(arrival:arrival,now:began) {
                        shareAfter = max(shareAfter,Date())
                        frameTime = .distantPast
                        transitionSource = .refresh
                        inputSince = .infinity
                        cursor = GlideCursor(width:cursor.width,height:cursor.height)
                    }
                    if arrival >= max(ownerFence,acceptingNotesSince), !checking, !reconnectingPhone,
                       ownerPrompt == nil, !touching, !redialing, displayCapture != nil {
                        // A capture gap temporarily makes the stream unusable.
                        // Hold only its failure receipt while awaiting a frame.
                        awaitView = inputSince == .infinity || feedback.pending != nil
                        if actionKind == .click || actionKind == .hotkey {
                            navigationRetry.refused(at:began)
                        }
                    }
                    throw GlideError("Waiting for a command based on the new screen.")
                }
                // The server can batch a tap and subsequent typing. Give the next
                // frame time to arrive instead of rejecting all but the first input.
                guard !reconnectingPhone else { throw GlideError("Phone control paused.") }
                let until = ContinuousClock.now.advanced(by:.milliseconds(1200))
                try await frameGate.wait(until:until) {
                    frameTime <= max(lastAction,shareAfter) && transition == current
                }
                diagnostics.frameWait(since:began)
                issue = transition != current ? .screenChanged : (!model.inputReady ? .inputUnavailable : .frameTimeout)
                guard transition == current, streaming, peerUsable, leftApp == model.backgrounded,
                      frameTime > max(lastAction,shareAfter), let geometry = screenGeometry,
                      model.latestFrame.map(valid) == true else { throw GlideError("Screen changed.") }
                issue = actionKind == .unknown ? .unsupported : .invalidAction
                guard !editBarrier.blocks(body,arrival:arrival) else {
                    issue = .oldView
                    staleSource = .inputRevision
                    deferEditHint()
                    throw GlideError("Check the field before typing.")
                }
                let verticalDrag = cursor.isVerticalDrag
                let reference = dragReference ?? publishedSample
                if kind == "computer.wait" || kind == "computer.sleep" {
                    let seconds = (body["duration"] ?? body["seconds"]) as? Double ?? ((body["ms"] as? Double ?? 250) / 1000)
                    try await Task.sleep(for:.seconds(min(2,max(0,seconds))))
                } else if kind == "computer.inspect" {
                    // Frames are sent continuously by the capture task.
                } else if let events = try cursor.contact(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, leftApp, model.backgrounded, let device, model.inputReady,
                          model.session?.id == device.id, model.latestFrame.map(valid) == true else {
                        throw GlideError("Touch unavailable.")
                    }
                    issue = .deliveryFailed
                    if !touching {
                        dragReference = reference
                        contactStart = began
                        lastMovement = 0
                    }
                    // Let vertical lists stop under the finger. Keep paging
                    // gestures quick and retain the longer icon drop hold.
                    let longPress = began-contactStart >= 0.5
                    if kind == "computer.release", lastMovement > 0, longPress || verticalDrag {
                        let remaining = (longPress ? 0.16 : 0.12) - (began-lastMovement)
                        if remaining > 0 { try await Task.sleep(for:.seconds(remaining)) }
                        guard transition == current, touching else { throw GlideError("Drag cancelled.") }
                    }
                    touching = true
                    resetTouchTimeout()
                    let motionStart = ContinuousClock.now
                    for (i,event) in events.enumerated() {
                        // Schedule against the start of this segment so transport
                        // delays do not compound with an extra delay at every point.
                        if i > 0 {
                            try await Task.sleep(until:motionStart.advanced(by:.milliseconds(i*22)),clock:.continuous)
                        }
                        try Task.checkCancellation()
                        guard transition == current, streaming, peerUsable, leftApp, model.backgrounded, model.inputReady,
                              model.session?.id == device.id, model.latestFrame.map(valid) == true else {
                            throw GlideError("Touch interrupted.")
                        }
                        try await device.command(geometry.command(for:event))
                    }
                    try Task.checkCancellation()
                    guard transition == current else { throw GlideError("Touch interrupted.") }
                    inputs += 1
                    if kind == "computer.move" { lastMovement = ProcessInfo.processInfo.systemUptime }
                    if kind == "computer.release" {
                        navigated = true
                        dragReference = nil
                        verticalScroll = verticalDrag
                        touching = false
                        contactTimeout?.cancel()
                        lastAction = Date()
                    }
                } else if let launch {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, !touching, cursor.dragStart == nil, model.inputReady,
                          let device, model.session?.id == device.id, model.latestFrame.map(valid) == true,
                          Date().timeIntervalSince(frameTime) < 1.5,
                          !failedLaunches.contains(launch) else { throw GlideError("Launch unavailable.") }
                    // An open callback acknowledges the handoff only. Require a fresh
                    // view before accepting another command, even across scene changes.
                    actionInFlight = true
                    defer { actionInFlight = false }
                    let sessionID = generation
                    let (opened,path) = try await launcher.openApp(launch) {
                        streaming && displayCapture?.usable == true && micRecovery == nil && !checking && generation == sessionID && model.session?.id == device.id
                    }
                    linkPath = path
                    pickupMs = launcher.pickupMs
                    serviceMs = launcher.serviceMs
                    try Task.checkCancellation()
                    guard sessionID == generation, streaming else { throw GlideError("Session changed.") }
                    if path.blocksRepeat { failedLaunches.insert(launch) }
                    issue = .deliveryFailed
                    guard opened || path.needsVerification else { throw GlideError("Use visual navigation.") }
                    // A timed-out request may still have foregrounded the app.
                    // Keep the navigation fence until a post-launch image is sent.
                    if opened { inputs += 1 }
                    else {
                        unconfirmed = true
                        failedInputs += 1
                        receipt["status"] = "failed"
                        receipt["code"] = "execution_failed"
                    }
                    navigated = true
                    lastAction = Date()
                    shareAfter = lastAction
                    frameTime = .distantPast
                } else if GlideCursor.requestsHome(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, model.session?.id == device.id, model.inputReady,
                          frameTime > lastAction,
                          Date().timeIntervalSince(frameTime) < 1.5, model.latestFrame.map(valid) == true
                    else { throw GlideError("Home unavailable.") }
                    issue = .deliveryFailed
                    actionInFlight = true
                    defer { actionInFlight = false }
                    try await device.command(.buttonTap(.home))
                    try Task.checkCancellation()
                    inputs += 1
                    lastAction = Date()
                    navigated = true
                    shareAfter = lastAction
                    frameTime = .distantPast
                    cursor = GlideCursor(width:cursor.width,height:cursor.height)
                } else if let action = try cursor.decode(body) {
                    issue = checking ? .safetyCheck : .inputUnavailable
                    guard !checking, let device, frameTime > lastAction,
                          GlideControlState.captureIsFresh(frameTime,now:Date()) else { throw GlideError("Input unavailable.") }
                    if case let .tap(x,y) = action { tapped = true; tapPoint = CGPoint(x:x,y:y) }
                    issue = .deliveryFailed
                    if case let .swipe(x,y,endX,endY,_) = action {
                        navigated = true
                        if kind == "computer.scroll" {
                            let distance = abs(endY-y)
                            if abs(endX-x) > distance { scrollStep = .horizontal }
                            else if distance < 0.15 { scrollStep = endY < y ? .fineDown : .fineUp }
                            else if distance < 0.4 { scrollStep = endY < y ? .normalDown : .normalUp }
                            else { scrollStep = endY < y ? .largeDown : .largeUp }
                        }
                        verticalScroll = kind != "computer.hotkey" && abs(endY-y) > abs(endX-x)
                    }
                    // Keep partial gestures and text out of the next actionable view.
                    actionInFlight = true
                    defer { actionInFlight = false }
                    let contextIsValid = { @MainActor in
                        self.transition == current && self.streaming && self.peerUsable && self.leftApp && model.backgrounded && model.inputReady &&
                        // Publication is frozen until delivery completes. Validate the
                        // latest capture, including orientation and input revision.
                        model.session?.id == device.id && model.latestFrame.map(self.valid) == true
                     }
                    if let parts = LiveText.keyboardActions(for: action) {
                        for part in parts {
                            try await PhoneInputDelivery.deliver(part,settleVertical:kind != "computer.hotkey",acknowledgesKeyRelease:true,contextIsValid:contextIsValid,send:{ event in
                                let command = try geometry.command(for:event)
                                if case .character = event {
                                    try await KeyRelease.send { try await device.command(command) }
                                } else {
                                    try await device.command(command)
                                }
                            })
                        }
                    } else if case let .typeText(text) = action {
                        guard contextIsValid() else { throw GlideError("Screen changed.") }
                        try await PairedLauncher.withStagedText(text) {
                            guard contextIsValid() else { throw GlideError("Screen changed.") }
                            try await KeyRelease.send {
                                try await device.command(.keyTap(.character("v"), modifiers: [.command]))
                            }
                        }
                    }
                    try Task.checkCancellation()
                    inputs += 1; lastAction = Date()
                }
                try Task.checkCancellation()
                guard micRecovery == nil, arrival >= acceptingNotesSince else {
                    issue = .screenChanged
                    throw GlideError("Microphone interrupted.")
                }
                if inputs > before && streaming {
                    idle.work(at:ProcessInfo.processInfo.systemUptime)
                    if note?.kind == .help || note?.kind == .done { display(nil) }
                }
                if (navigated || tapped) && streaming {
                    if note == nil {
                        display(SessionNote(.progress,verticalScroll ? "Scrolling…" : "Checking the screen…"))
                    }
                    let sentAt = lastAction
                    confirmedAction = nil
                    let handoff = launch != nil || GlideCursor.requestsHome(body)
                    let motion: ScreenConfirmation.Kind = verticalScroll || scrollStep != nil ? .scroll : .navigation
                    defer { if handoff { previousLaunchFrame = nil } }
                    if handoff {
                        previousLaunchFrame = nil
                        diagnostics.beginLaunchObservation()
                    }
                    confirmation = ScreenConfirmation(before:reference,kind:tapped ? .tap : (handoff ? .launch : motion),
                                                      foregroundHome:foregroundHome)
                    feedback.began(at:lastAction,tap:tapped,target:tapPoint)
                    if navigated { cursor = GlideCursor(width:cursor.width,height:cursor.height) }
                    // Wait for a post-input image before acknowledging a tap or lift. If
                    // capture stalls, retain the guard against stale input.
                    let timeout = ContinuousClock.now.advanced(by:.milliseconds(2600))
                    try await frameGate.wait(until:timeout) {
                        feedback.pending != nil && streaming
                    }
                    // Slow captures may not have produced a comparable pair yet.
                    // Allow one bounded recovery for any input, waking on publication.
                    if feedback.pending == sentAt, streaming, confirmation?.needsRecovery == true {
                        try await frameGate.wait(until:timeout.advanced(by:.milliseconds(2600))) {
                            feedback.pending == sentAt && streaming
                        }
                    }
                    if feedback.pending != nil && streaming {
                        let unchanged = confirmation?.unchanged == true
                        if !unchanged { diagnostics.navigationTimeout() }
                        // Do not certify a no-op or replay it. Require a new observation
                        // before accepting any further input, including queued commands.
                        confirmation = nil
                        feedback.published(at:ProcessInfo.processInfo.systemUptime)
                        transitionSource = .confirmationTimeout
                        inputSince = .infinity
                        shareAfter = Date()
                        frameTime = .distantPast
                        issue = unchanged ? .noVisibleChange : .frameTimeout
                        throw GlideError("No visible response to input.")
                    }
                    guard confirmedAction == sentAt, streaming else {
                        issue = .screenChanged
                        throw GlideError("Observation interrupted.")
                    }
                    // Delivery alone does not prove the previous problem cleared.
                    lastHelp = nil
                    recovery = ScreenRecovery()
                    screenDelay = Date().timeIntervalSince(sentAt)
                }
                let outcome: GlideReport.Result = unconfirmed ? .deliveryFailed : (inputs > before ? .accepted : .processed)
                diagnostics.record(actionKind,outcome,since:began,arrival:arrival,scroll:scrollStep,
                                   link:linkPath,pickupMs:pickupMs,serviceMs:serviceMs)
                if let screenDelay {
                    if tapped { diagnostics.tapFrame(delay:screenDelay) }
                    else { diagnostics.navigationFrame(delay:screenDelay) }
                }
                if outcome == .accepted {
                    if [.click,.launch,.home].contains(actionKind) {
                        editBarrier.focused(arrival:arrival,confirmed:ProcessInfo.processInfo.systemUptime)
                    }
                    if [.text,.press,.launch,.home].contains(actionKind) {
                        editHint?.cancel()
                        editHint = nil
                    }
                    routineHelp = RoutineHelpHistory()
                    resetNavigationRetry()
                    callRecovery.actionSucceeded()
                    if let elapsed = phoneRecovery.accepted(arrival:arrival,now:ProcessInfo.processInfo.systemUptime) {
                        SkyPhoneAnalytics.phoneRecovery("next_action",attempt:phoneRecovery.attempts,elapsed:elapsed)
                    }
                }
                if outcome == .accepted && !recordedFirstPhoneAction {
                    recordedFirstPhoneAction = true
                    UserDefaults.standard.set(true,forKey:Self.actionHintDismissedKey)
                    SkyPhoneAnalytics.trackSessionMilestone(.firstPhoneAction,elapsed:ProcessInfo.processInfo.systemUptime-origin,attempt:sessionAttempt)
                }
            } catch {
                try Task.checkCancellation()
                cancelContact()
                if let delivery = error as? PhoneInputDelivery.Failure {
                    switch delivery {
                    case .contextChanged: issue = .contextChanged
                    case .invalidAction: issue = .invalidAction
                    }
                }
                diagnostics.record(actionKind,issue,since:began,arrival:arrival,scroll:scrollStep,link:linkPath,
                                   pickupMs:pickupMs,serviceMs:serviceMs,staleSource:staleSource,
                                   rejectedPress:actionKind == .press && issue == .invalidAction ? .init(body) : nil)
                if streaming && arrival >= acceptingNotesSince && !checking {
                    switch issue {
                    case .unsupported,
                         .invalidAction where actionKind != .click:
                        if actionKind == .press && issue == .invalidAction && launch == nil {
                            editBarrier.rejected(now:ProcessInfo.processInfo.systemUptime)
                            deferEditHint()
                        } else if launch == nil {
                            display(SessionNote(.help,"I can’t perform that action on this iPhone."))
                        }
                    case .invalidAction, .inputUnavailable, .frameTimeout, .screenChanged, .noVisibleChange,
                         .deliveryFailed where launch == nil:
                        if note?.kind == .progress { display(nil) }
                        if recovery.missed(at:ProcessInfo.processInfo.systemUptime,countedInBatch:&countedMiss) {
                            display(SessionNote(.help,"Check the last action on your phone before continuing."))
                        }
                    default: break
                    }
                }
                // Keep stale commands blocked. Use the previously accepted
                // failure receipt without replaying input on a changed screen.
                if issue != .oldView { failedInputs += 1 }
                receipt["status"] = "failed"
                receipt["code"] = "execution_failed"
            }
            receipt["timestamp"] = Int((ProcessInfo.processInfo.systemUptime-origin)*1e6)
            receipts[id] = receipt; replies?.append(receipt,afterFrame:awaitView)
        }
    }
}
