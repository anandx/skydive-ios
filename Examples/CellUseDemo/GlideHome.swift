import AVFAudio
import Combine
import NetworkExtension
import SwiftUI
import UserNotifications
import SafariServices
import UniformTypeIdentifiers

private struct ReplyVolumeWarning: View {
    @Environment(\.scenePhase) private var phase
    @State private var muted = AVAudioSession.sharedInstance().outputVolume == 0

    var body: some View {
        VStack {
            if muted {
                Label("Turn up the volume to hear replies.", systemImage: "speaker.slash.fill")
                    .font(.footnote)
                    .accessibilityIdentifier("spokenRepliesMuted")
                    .padding(.bottom, 8)
            }
        }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)
            .map { $0 == 0 }.removeDuplicates().receive(on: DispatchQueue.main)) { muted = $0 }
        .onChange(of: phase) { _, next in
            if next == .active { muted = AVAudioSession.sharedInstance().outputVolume == 0 }
        }
    }
}

private struct ApprovalPage: Identifiable {
    let url: URL
    let id = UUID()
}

private struct ApprovalBrowser: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url:url)
    }
    func updateUIViewController(_ controller:SFSafariViewController,context:Context) {}
}

private struct PresentedReply: Identifiable {
    let id = UUID()
    let text: String
}

struct GlideHome: View {
    @Environment(\.openURL) private var openURL
    @State private var vpnChoice = VPNChoice(.session)
    @State private var model = ProbeModel()
    @State private var account = GlideAccount()
    @State private var live = GlideLive()
    @AppStorage(GlideLive.actionHintDismissedKey) private var actionHintDismissed = false
    @State private var updateStatus: TestFlightUpdate.Status?
    private var availableBuild: Int? { updateStatus?.bannerBuild(dismissed: dismissedBuild) }
    @State private var lastUpdateCheck: Date?
    @AppStorage("skyphone.dismissedTestFlightBuild") private var dismissedBuild = 0
    @State private var composing = false
    @AppStorage("glide.connectedOnce") private var returning = false
    @State private var reconnect: Task<Void,Never>?
    @State private var startCancellation: SkyPhoneAnalytics.SessionAttempt.Exit?
    @State private var cellularPathRevision: UInt64 = 0
    @State private var cellularStep: CellularStartup?
    @State private var retainedWiFiRetry = false
    @State private var cellularMessage = ""
    @AppStorage(PhoneSetupRecovery.key) private var recovery = PhoneSetupRecovery.none
    private var hasPhone: Bool { returning || model.phoneReady }
    private var canStart: Bool { recovery == .none && hasPhone }
    private var resumingSetup: Bool {
        recovery != .none && account.signedIn && !account.busy && !account.checkingAccess &&
        !needsInitialCheck && !account.skydiveAccessDenied && !account.needsAccessDecision &&
        !live.active && reconnect == nil && cellularStep == nil && !showVPNWarning
    }
    @State private var showAccessConfirmation = false
    @State private var login: Task<Void,Never>?
    @State private var settings = false
    @State private var showSignInDetails = false
    @State private var showNotifications = false
    @State private var returnedFromSession = false
    @AppStorage(SessionNotifications.preference) private var alwaysNotify = true
    @State private var setup = false
    @State private var localTest = false
    @State private var restoreFailed = false
    @State private var finishingSetup = false
    private var choosingLogin: Bool { !account.signedIn && !account.busy }
    private var connectedBeforeSetup: Bool {
        account.signedIn && !hasPhone && recovery == .none && account.availability == .available && !account.checkingAccess &&
        !account.skydiveAccessDenied && !account.needsAccessDecision && !live.active && reconnect == nil
    }
    @State private var confirmAccountSwitch = false
    @State private var page: ApprovalPage?
    @State private var copied = false
    @AppStorage("skydive.shareConsent.v2") private var shortcutConsent = false
    @State private var share = false
    @State private var explainNotifications = false
    @State private var resumeAfterNotifications = false
    @State private var problem = ""
    @State private var phoneIssue: HomeReconnect?
    @State private var reconnectOnOpen = false
    @State private var verifiedReconnect = false

    // Unexpected loss itself sets closing while the old session drains.
    // Only user actions or a superseding flow should retire the baseline.
    // A previous session error does not invalidate a saved route. Observation
    // is read-only. Home still gives account and VPN decisions priority.
    private var canRememberHomeRoute: Bool {
        returning && account.signedIn && !live.active && reconnect == nil && (!setup || verifiedReconnect) &&
        cellularStep == nil && recovery == .none &&
        problem.isEmpty && phoneIssue == nil
    }

    // Settings or a completed test can cover Home. Compare the route only
    // after dismissal. Explicit connects and disconnects forget the baseline.
    private var watchingHomeRoute: Bool {
        canRememberHomeRoute && !setup && !settings && !localTest
    }

    // A verified route can disappear while a completed check still covers Home,
    // even without a scene change. Compare it after the sheet closes.
    private func rememberVerifiedRoute() {
        phoneIssue = nil
        // PhoneSetup has cleared recovery, but Home's AppStorage can still
        // hold the old value. Only record here. Observation rechecks eligibility.
        if returning && account.signedIn && !live.active && reconnect == nil && cellularStep == nil && problem.isEmpty {
            model.localConnection.rememberRoute()
        }
    }

    private func traceHomeRoute(_ event: String) {
        HomeRouteTrace.record("\(event) phase=\(phase) eligible=\(watchingHomeRoute) closing=\(model.closing) background=\(model.backgrounded) live=\(live.active) starting=\(reconnect != nil) setup=\(setup) settings=\(settings) test=\(localTest) recovery=\(recovery) problem=\(!problem.isEmpty) message=\(!live.message.isEmpty) timeout=\(live.sharingTimedOut) issue=\(phoneIssue != nil)")
    }

    private func handleDiscoveryFailure(_ issue: DiscoveryIssue, savedPhone: String?) {
        // A saved route can drop during Start, after the foreground observer has stopped.
        if issue == .vpnDisconnected, returning, recovery == .none, savedPhone?.isEmpty == false {
            phoneIssue = .routeChanged
        } else if let step = PhoneSetupRecovery(issue:issue) {
            recovery = step
        } else {
            problem = issue.guidance
        }
    }

    private var homeIssue: HomeReconnect? {
        guard returning, offerSessionTest, problem.isEmpty, recovery == .none,
              account.availability != .unavailable else { return nil }
        return phoneIssue
    }
    @State private var expandedReply: PresentedReply?
    @State private var inbox = ReplyInbox.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric private var orbSize = 164.0
    private let ink = Color(red:0.09,green:0.16,blue:0.26)
    private let blue = Color(red:0.14,green:0.35,blue:0.88)
    private var needsInitialCheck: Bool {
        account.needsInitialCheck(returning:returning)
    }

    private func checkAccess(_ source: SkyPhoneAnalytics.AccessSource) async {
        let after403 = account.requiresAccessRecheck
        if let result = await account.checkAccess() {
            if source == .retry { live.clearSessionMessage() }
            SkyPhoneAnalytics.accessChecked(result,source:source,failure:account.accessFailure,after403:after403)
        }
    }

    private func recheckDeniedAccess() async {
        guard let result = await account.recheckDeniedAccess() else { return }
        live.clearSessionMessage()
        SkyPhoneAnalytics.denialRechecked(result,failure:account.accessFailure)
    }

    private var showVPNWarning: Bool {
        model.chatGPTUnreachable && !account.needsAccessDecision && !account.skydiveAccessDenied &&
        !account.checkingAccess && !needsInitialCheck &&
        !live.active && !account.busy && reconnect == nil && hasPhone && problem.isEmpty
    }

    // A normal Stop or hangup clears the session message. Keep access and
    // VPN recovery focused on their own actions, even after an earlier failure.
    private var offerSessionTest: Bool {
        guard hasPhone, account.signedIn, !account.busy, !account.checkingAccess,
              !needsInitialCheck, !account.skydiveAccessDenied, !account.needsAccessDecision,
              !account.requiresAccessRecheck, !showVPNWarning, cellularStep == nil,
              !live.active, reconnect == nil, !setup else { return false }
        if recovery != .none { return recovery == .verification }
        return problem.isEmpty ? (phoneIssue != nil || !live.message.isEmpty) : restoreFailed
    }

    private var accessConfirmation: some View {
        Label("Skydive access confirmed",systemImage:"checkmark.circle.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color(red:0.02,green:0.43,blue:0.24))
            .fixedSize(horizontal:false,vertical:true)
    }

    private var skipArrival: Bool {
        account.checkingAccess || account.availability != nil ||
        reduceMotion || textSize.isAccessibilitySize || showsReply || live.active ||
        reconnect != nil || settings || setup || share || SkydiveLaunch.shared.pending != nil
    }

    private var title: String {
        if reconnect != nil { return "Getting ready…" }
        if live.connected {
            if live.reconnectingPhone { return "Reconnecting to iPhone…" }
            if let issue = live.issue { return issue.title }
            if live.paused { return "Paused" }
            if live.speech.playing { return "Speaking" }
            if live.quietInput { return "No sound detected" }
            if let note = live.note {
                switch note.kind {
                case .reply: return "Reply"
                case .done: return "Done"
                case .help: return "Needs help"
                case .progress: return "Working"
                }
            }
            return live.audioReady ? "Listening" : "Connecting…"
        }
        if live.active { return "Connecting…" }
        if account.busy { return account.code.isEmpty ? "Connecting…" : "Approve on OpenAI" }
        if showVPNWarning { return "Check your connection" }
        if !account.signedIn { return "Connect ChatGPT" }
        if account.checkingAccess || needsInitialCheck { return "Checking Skydive access…" }
        if resumingSetup { return "Finish phone setup" }
        if connectedBeforeSetup { return "ChatGPT connected" }
        if account.skydiveAccessDenied { return "ChatGPT session declined" }
        if account.availability == .unavailable { return "Skydive unavailable" }
        if account.needsAccessDecision { return "Couldn’t verify access" }
        if let homeIssue { return homeIssue.title }
        return canStart ? "Ready to dive?" : "Connect this iPhone"
    }
    private var sharingDisclosure: String {
        "OpenAI can hear you and see your full screen."
    }
    private var subtitle: String {
        if reconnect != nil { return "Keep your iPhone upright while SkyPhone connects." }
        if showVPNWarning { return model.vpnRecoveryHint }
        if resumingSetup { return recovery.guidance }
        if live.reconnectingPhone { return "Control is paused. You can still stop sharing." }
        if let homeIssue { return homeIssue.detail }
        if let issue = live.issue { return issue.hint }
        if live.active { return live.quietInput || live.paused ? live.message : live.note?.text ?? live.message }
        if account.busy {
            if account.code.isEmpty { return "Finish signing in with OpenAI." }
            return copied ? "Paste the code on OpenAI’s page and approve. Tap Done to return." : "Copy the code and open OpenAI in one tap."
        }
        if !account.signedIn {
            return canStart ? "Choose the account you want to use with SkyPhone." : "Sign in to check your Skydive access."
        }
        if connectedBeforeSetup { return "Set up phone control to start using voice commands." }
        if account.checkingAccess || needsInitialCheck { return "Your screen and microphone are off." }
        if account.skydiveAccessDenied {
            switch account.denialCheck {
            case .unavailable: return "Skydive isn’t available for this account right now. Switch accounts or check again later."
            case .unknown: return account.accessFailure?.hint ?? "Couldn’t verify Skydive access. Check your connection and try again."
            case .saveFailed: return "Couldn’t save the access check. Unlock your iPhone and try again."
            case nil where account.showSessionHelp:
                return "Your access check passed, but ChatGPT declined another session (HTTP 403). Keep your pairing. Try again later or report the issue in Settings → Send Feedback."
            default: return "ChatGPT declined this session (HTTP 403). Check Skydive access again or switch accounts."
            }
        }
        if account.availability == .unavailable {
            return "Skydive isn’t available for this ChatGPT account right now. Switch accounts or check again later."
        }
        if account.needsAccessDecision, let failure = account.accessFailure { return failure.hint }
        if account.requiresAccessRecheck {
            return "ChatGPT refused the session (HTTP 403). Try a network where ChatGPT works, then check access again."
        }
        if account.needsAccessDecision {
            return "Check your connection and try again. If you continue, SkyPhone will verify access when you start a session."
        }
        return canStart ? sharingDisclosure : "Set up screen sharing and touch control."
    }
    private var showsReply: Bool {
        live.active && live.note != nil && live.issue == nil && !live.quietInput && !live.paused
    }

    private var actionTitle: String {
        if reconnect != nil { return "Cancel" }
        if account.busy { return "Cancel sign-in" }
        if !account.signedIn { return "Continue with ChatGPT" }
        if account.checkingAccess || needsInitialCheck { return "Checking access…" }
        if account.skydiveAccessDenied {
            return account.showSessionHelp ? "Troubleshoot session" : "Check access again"
        }
        if account.availability == .unavailable { return "Switch ChatGPT account" }
        if account.needsAccessDecision { return "Check again" }
        if recovery != .none { return "Resume setup" }
        return canStart ? "Start sharing" : "Set up phone control"
    }

    private func handleShortcut() {
        guard phase == .active, SkydiveLaunch.shared.consume() else { return }
        guard cellularStep == nil, !live.active, reconnect == nil, !account.busy, !setup, !localTest,
              !share, !explainNotifications, !resumeAfterNotifications, !inbox.presented, page == nil else { return }
        account.restoreIfNeeded()
        guard !account.skydiveAccessDenied, !account.needsAccessDecision, !needsInitialCheck else { return }
        if settings {
            settings = false
            problem = canStart ? "Settings closed. Tap Start sharing when you’re ready." : ""
            return
        }
        beginSharing(fromShortcut:true)
    }

    private func startLogin(usingCode: Bool) {
        guard choosingLogin, login == nil else { return }
        SkyPhoneAnalytics.gate(.signInPrompt)
        problem = ""
        login = Task { @MainActor in
            defer { login = nil }
            copied = false
            SkyPhoneAnalytics.gate(.login, codeLogin:usingCode)
            do {
                if usingCode { try await account.login() }
                else { try await account.browserLogin(browser: SharedBrowser.current()) }
                SkyPhoneAnalytics.gate(.signedIn, codeLogin:usingCode)
                await checkAccess(usingCode ? .code : .browser)
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                SkyPhoneAnalytics.gate(.blocked, reason:cancelled ? .signInCancelled : .signInFailed, codeLogin:usingCode)
                if !cancelled { problem = error.localizedDescription }
            }
        }
    }

    private func beginSharing(fromShortcut: Bool) {
        // Check access on the current network before starting phone or VPN setup.
        if !account.signedIn {
            // A shortcut may surface login but must never initiate authorization.
            if !fromShortcut { startLogin(usingCode:false) }
        }
        else if account.checkingAccess || needsInitialCheck { return }
        else if account.skydiveAccessDenied {
            guard !fromShortcut else { return }
            if account.showSessionHelp {
                openURL(URL(string: "https://skyphone.anandxyz.chatgpt.site/troubleshooting.html#session")!)
            } else {
                Task { await recheckDeniedAccess() }
            }
        }
        else if account.availability == .unavailable { confirmAccountSwitch = true }
        else if account.needsAccessDecision { Task { await checkAccess(.retry) } }
        else if homeIssue != nil {
            guard !fromShortcut else { return }
            reconnectOnOpen = true
            setup = true
        }
        else if !canStart { problem = ""; setup = true }
        else if fromShortcut && !shortcutConsent { SkyPhoneAnalytics.gate(.share); share = true }
        else { startSession() }
    }

    // The View captured by a Task can have an old environment phase.
    // Keep ownership of this one explicit start across brief system overlays.
    // Background and Cancel both cancel reconnect, even on a rapid return.
    private func waitForActiveStart() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while UIApplication.shared.applicationState == .inactive && !model.backgrounded {
            guard ContinuousClock.now < deadline else { return false }
            do { try await Task.sleep(for:.milliseconds(50)) }
            catch { return false }
        }
        return !Task.isCancelled && !model.backgrounded && UIApplication.shared.applicationState == .active
    }

    // Control Center can change radios during a sample or while we wait
    // for the app to return. Allow one fresh reading after an interruption.
    private func recoveryPath(for step: CellularStartup) async -> CellularStartup.Path? {
        for _ in 0..<2 {
            guard await waitForActiveStart(), cellularStep == step else { return nil }
            let revision = cellularPathRevision
            let path = await CellularStartup.Path.sample()
            guard !Task.isCancelled, !model.backgrounded, cellularStep == step else { return nil }
            if revision == cellularPathRevision, UIApplication.shared.applicationState == .active {
                return path
            }
        }
        return nil
    }

    private func cancelCellularStartup() {
        reconnect?.cancel()
        cellularStep = nil
        problem = CellularStartup.restoreHint
        if reconnect == nil && !model.closing && !live.active && (model.hasSession || model.discoveryActive) {
            reconnect = Task { @MainActor in
                defer { reconnect = nil }
                await model.stop()
            }
        }
    }

    private func continueCellularStartup(_ switching: Bool = false) {
        guard let step = cellularStep, reconnect == nil, phase == .active, !live.active else { return }
        cellularMessage = ""
        reconnect = Task { @MainActor in
            defer { reconnect = nil }
            guard let path = await recoveryPath(for: step) else {
                cancelCellularStartup()
                if !model.closing && !live.active { await model.stop() }
                return
            }
            guard step.accepts(path) else {
                cellularMessage = step == .pause
                    ? "Stay in Airplane Mode with Wi-Fi off, or turn off Cellular Data. Then retry."
                    : "Once you’re back online, tap Start sharing again."
                return
            }
            guard account.signedIn, !account.checkingAccess, !account.busy,
                  !account.skydiveAccessDenied, !account.needsAccessDecision, !needsInitialCheck,
                  !model.backgrounded, !live.active else {
                cellularStep = nil
                problem = CellularStartup.restoreHint
                if !model.closing && !live.active { await model.stop() }
                return
            }

            if step == .resume {
                cellularStep = nil
                guard model.readyToStream, model.localConnection.status == .connected else {
                    restoreFailed = true
                    problem = "Phone control was interrupted. Tap Start sharing to reconnect."
                    if !model.closing { await model.stop() }
                    return
                }
                if path == .cellular { model.allowCellularRestart() }
                model.checkVPNReachability()
                let meter = Task { await account.usage() }
                live.start(model,account,meter:meter,tappedAt:ProcessInfo.processInfo.systemUptime,attempt:.init(.cellularResume))
                return
            }

            // Restore only the previously approved local route. Never prompt
            // for a different VPN or launch voice during the offline step.
            let saved = UserDefaults.standard.string(forKey:"glide.lastPhone")
            var stage: PhoneCheck?
            do {
                guard model.localConnection.status == .connected else { throw GlideReconnectError.tunnel }
                try await model.restorePhone(check: { stage = $0 })
                guard await waitForActiveStart(), !Task.isCancelled, !model.backgrounded,
                      cellularStep == .pause, model.readyToStream else { throw CancellationError() }
                cellularStep = .resume
            } catch {
                // Preserve the prompt once on an early manual retry. No automatic
                // connection, VPN change or sharing when Wi-Fi becomes available.
                var retain = false
                if switching, !retainedWiFiRetry, path == .wifi, stage == .discovery,
                   (error as? DiscoveryIssue) == .verificationFailed,
                   let saved, !saved.isEmpty, !Task.isCancelled {
                    retain = CellularStartup.eligible(await model.verification(for:saved)?.1)
                }
                if !model.closing && !live.active { await model.stop() }
                guard !Task.isCancelled, cellularStep == .pause else { return }
                if retain, phase == .active, !model.backgrounded, !model.closing,
                   !live.active, model.localConnection.status == .connected,
                   !model.localConnection.usingExistingRoute,
                   saved == UserDefaults.standard.string(forKey:"glide.lastPhone") {
                    retainedWiFiRetry = true
                    return
                }
                cellularStep = nil
                problem = path == .wifi
                    ? "SkyPhone couldn’t reconnect to your phone. Check your Wi-Fi connection and try again."
                    : "Turn off Airplane Mode or turn Cellular Data back on. Join Wi-Fi and try again."
            }
        }
    }

    private func startSession(checkNotifications: Bool = true) {
        guard cellularStep == nil, canStart else { return }
        guard reconnect == nil, !live.active, account.signedIn, !account.skydiveAccessDenied, !account.needsAccessDecision, !needsInitialCheck else { return }
        problem = ""
        restoreFailed = false
        phoneIssue = nil
        live.clearSessionMessage()
        startCancellation = nil
        reconnect = Task { @MainActor in
            defer { reconnect = nil }
            if checkNotifications && alwaysNotify {
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                guard await waitForActiveStart(), !Task.isCancelled else {
                    if !Task.isCancelled { problem = "Keep SkyPhone open and tap Start sharing to try again." }
                    return
                }
                if settings.authorizationStatus == .notDetermined {
                    explainNotifications = true
                    return
                }
            }
            guard !Task.isCancelled else { return }
            SkyPhoneAnalytics.gate(.start)
            let attempt = SkyPhoneAnalytics.SessionAttempt(.standard)
            var exit: SkyPhoneAnalytics.SessionAttempt.Exit? = .restoreInterrupted
            defer { if let exit { attempt.interrupted(startCancellation ?? exit) } }
            var lastCheck: PhoneCheck?
            let tap = ProcessInfo.processInfo.systemUptime
            do {
                guard !Task.isCancelled else { return }
                let meter = Task { await account.usage() }
                do {
                    if try await !model.resumeCellularLink() {
                        try await model.restorePhone(confirmSwitch: {
                            let accepted = await vpnChoice.confirm()
                            if !accepted && !Task.isCancelled { exit = .vpnDismissed; recovery = .vpn }
                            return accepted
                        }, onConflict: { model in
                            let accepted = await vpnChoice.recover(model)
                            if !accepted && !Task.isCancelled { exit = .vpnDismissed; recovery = .vpn }
                            return accepted
                        }, check: { lastCheck = $0 })
                    }
                }
                catch { meter.cancel(); throw error }
                let active = await waitForActiveStart()
                guard active, !Task.isCancelled, !model.backgrounded, !live.active,
                      account.signedIn, !account.skydiveAccessDenied else {
                    if !Task.isCancelled {
                        if model.backgrounded || UIApplication.shared.applicationState == .background {
                            exit = .backgrounded
                            problem = "Start interrupted. Keep SkyPhone open and tap Start sharing again."
                        } else if !active {
                            exit = .inactiveTimeout
                            problem = "Keep SkyPhone open and tap Start sharing to try again."
                        } else {
                            exit = .eligibilityChanged
                        }
                    }
                    meter.cancel()
                    if !model.closing && !live.active { await model.stop() }
                    return
                }
                exit = nil
                live.start(model,account,meter:meter,tappedAt:tap,attempt:attempt)
            } catch {
                guard !Task.isCancelled else { return }
                if error is CancellationError {
                    if exit == .restoreInterrupted {
                        problem = "Phone control was interrupted. Tap Start sharing to reconnect."
                    }
                    return
                }
                exit = .restoreFailed
                SkyPhoneAnalytics.gate(.blocked, reason:.restoreFailed)
                defer { restoreFailed = !problem.isEmpty && !Task.isCancelled }
                if let issue = error as? DiscoveryIssue {
                    if issue == .verificationFailed,
                       let id = UserDefaults.standard.string(forKey:"glide.lastPhone"),
                       CellularStartup.eligible(await model.verification(for:id)?.1),
                       await CellularStartup.Path.sample() == .cellular,
                       await waitForActiveStart(), !Task.isCancelled, !model.backgrounded,
                       model.localConnection.status == .connected, !live.active {
                        cellularMessage = ""
                        exit = .cellularRecovery
                        retainedWiFiRetry = false
                        cellularStep = .pause
                        return
                    }
                    // Only persist a failure after ruling out cellular recovery.
                    guard !Task.isCancelled else { return }
                    handleDiscoveryFailure(issue, savedPhone: UserDefaults.standard.string(forKey:"glide.lastPhone"))
                    return
                }
                switch error as? GlideReconnectError {
                case .pairing, .choose: setup = true
                case .tunnel: recovery = .vpn
                case .network: problem = "Check Wi-Fi and SkyPhone’s Local Network permission, then try again."
                case .busy: problem = "Phone control is busy. Try again in a moment."
                default:
                    switch model.lastFailure {
                    case .peerAuthenticationFailed, .pairingRejected: recovery = .pairAgain
                    case .needsPairing, .corruptPairingRecord:
                        problem = "SkyPhone couldn’t verify your pairing. Open Settings, then Phone control to pair again."
                    case .developerImageUnavailable, .developerImageIncompatible:
                        problem = "Open Settings → Phone control → Reconnect → Prepare iPhone to install the developer image."
                    case .developerModeDisabled: problem = "Turn on Developer Mode in Settings under Privacy & Security."
                    case .secureConnectionFailed: recovery = .verification
                    case .deviceLocked: problem = "Unlock this iPhone and try again."
                    default:
                        phoneIssue = HomeReconnect(check:lastCheck, routeChanged:model.localConnection.status != .connected)
                    }
                }
            }
        }
    }

    private func openLiveReply() {
        if let note = live.unreadUpdate ?? live.note {
            live.markUpdateRead()
            if let saved = inbox.items.first, saved.note == note { inbox.open(saved.id) }
            else { expandedReply = PresentedReply(text:note.text) }
        } else {
            inbox.open(inbox.items.first?.id)
        }
    }

    private var sessionControls: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:10)) : AnyLayout(HStackLayout(spacing:10))
        return layout {
            if live.streaming, live.ownerPrompt == nil {
                Button { composing.toggle() } label: {
                    Image(systemName:composing ? "keyboard.chevron.compact.down" : "keyboard")
                        .frame(width:46,height:46).background(blue.opacity(0.08),in:Circle())
                }
                .accessibilityLabel(composing ? "Hide keyboard" : "Type a message")
            }
            if live.connected {
                Button {
                    if live.paused { live.resumeFromButton(model) } else { live.pause() }
                } label: {
                    Label(live.needsUnmute ? "Unmute and resume" : live.paused ? "Resume" : "Pause",
                          systemImage:live.paused ? "play.fill" : "pause.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal,20).padding(.vertical,10)
                        .frame(minWidth:100,minHeight:46)
                        .background(blue.opacity(0.08),in:Capsule())
                        .contentShape(Capsule())
                }
            }
            Button {
                live.stop(allowCellularRestart:true)
            } label: {
                Label("Stop",systemImage:"stop.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal,20).padding(.vertical,10)
                    .frame(minWidth:100,minHeight:46)
                    .background(blue.opacity(0.08),in:Capsule())
                    .contentShape(Capsule())
            }
            .accessibilityLabel("Stop session")
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 690 || textSize >= .xxLarge
            let replySpacing = compact ? 20.0 : min(56,geo.size.height * 0.07)
            let prioritizeVPNCheck = showVPNWarning && account.signedIn && model.possibleVPNConflict
            let primaryTitle = prioritizeVPNCheck ? (model.checkingVPN ? "Checking…" : "Check again") : (homeIssue == nil ? actionTitle : "Reconnect")
            let readyToShare = canStart && account.signedIn && !live.active && reconnect == nil &&
                !account.busy && !account.needsAccessDecision && !account.skydiveAccessDenied &&
                !showVPNWarning && live.issue == nil && !account.checkingAccess && !needsInitialCheck
            let content = VStack(spacing:0) {
                HStack(spacing:7) { Image("SkydiveMark").resizable().frame(width:23,height:23); Text("SkyPhone") }.font(.title2.bold()).padding(.top,compact ? 16 : 26)
                    .frame(maxWidth:.infinity)
                    .overlay(alignment:.topLeading) {
                        if account.signedIn {
                            Button { inbox.open() } label: {
                                Image(systemName:"bubble.left.and.text.bubble.right").font(.title3).padding(12)
                            }.accessibilityLabel("Replies").padding(.top,14).disabled(reconnect != nil)
                        } else if choosingLogin {
                            Button { showSignInDetails = true } label: {
                                Image(systemName:"info.circle").font(.title3)
                                    .frame(width:44,height:44).contentShape(Rectangle())
                            }.accessibilityLabel("About sign-in").padding(.top,14)
                        }
                    }
                    .overlay(alignment:.topTrailing) {
                        Button { settings = true } label: {
                            Image(systemName:"gearshape").font(.title3)
                                .frame(width:44,height:44)
                                .contentShape(Rectangle())
                        }.accessibilityLabel("Settings")
                        .padding(.top,14).disabled(account.busy || account.checkingAccess || reconnect != nil)
                    }
                if let build = availableBuild, !live.active,
                   reconnect == nil, !account.busy, !showVPNWarning, cellularStep == nil {
                    HStack(spacing: 8) {
                        Link(destination: TestFlightUpdate.invitation) {
                            Label("Build \(build) available in TestFlight", systemImage: "arrow.down.circle")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        Button { dismissedBuild = build } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Dismiss update for build \(build)")
                    }
                    .padding(.leading, 12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.top, 10)
                }
                if !showsReply {
                    Spacer(minLength:compact ? 12 : 30)
                }
                let d = min(orbSize,geo.size.width*0.46,geo.size.height*(compact ? 0.15 : 0.25))
                if showVPNWarning {
                    Image("LaunchBloom").resizable().frame(width:d * 0.8,height:d * 0.8)
                        .overlay(alignment:.bottomTrailing) {
                            Image(systemName:"network.slash").font(.title2.bold())
                                .foregroundStyle(ink).padding(10)
                                .background(Color(red:1,green:0.93,blue:0.78),in:Circle())
                                .overlay { Circle().strokeBorder(.white,lineWidth:2) }
                        }.accessibilityHidden(true)
                } else {
                    SkydiveBloom(size:d,listening:live.streaming,
                                 visible:!setup && !settings && page == nil && !share && !account.busy && !confirmAccountSwitch)
                        .scaleEffect(reduceMotion ? 1 : (live.streaming ? 1.055 : (live.active || reconnect != nil ? 0.96 : 1)))
                        .animation(reduceMotion ? nil : .spring(duration:0.45,bounce:0.19),value:live.streaming)
                        .animation(reduceMotion ? nil : .easeInOut(duration:0.22),value:live.active || reconnect != nil)
                        .overlay(alignment:.bottomTrailing) {
                            if connectedBeforeSetup {
                                Image(systemName:"checkmark.circle.fill")
                                    .symbolRenderingMode(.palette).foregroundStyle(.white,Color(red:0.05,green:0.54,blue:0.35))
                                    .font(.system(size:d * 0.27)).padding(3).background(.white,in:Circle())
                                    .accessibilityHidden(true)
                            } else if (account.skydiveAccessDenied || account.availability == .unavailable) && !live.active {
                                let badgeSize = d * 0.23
                                Image(systemName:"xmark")
                                    .font(.system(size:badgeSize * 0.39,weight:.bold))
                                    .foregroundStyle(Color(red:0.48,green:0.27,blue:0.05))
                                    .frame(width:badgeSize,height:badgeSize)
                                    .background(Color(red:1,green:0.93,blue:0.78),in:Circle())
                                    .overlay { Circle().strokeBorder(.white,lineWidth:2) }
                                    .padding([.trailing,.bottom],d * 0.05)
                                    .accessibilityHidden(true)
                            }
                        }
                        .modifier(SkydiveArrival(size:d, viewport:geo.size, insets:geo.safeAreaInsets, skip:skipArrival))
                        .zIndex(1)
                        .padding(.vertical,showsReply ? replySpacing : 0)
                }
                Text(title)
                    .font(showsReply ? .headline : .system(size:30,weight:.bold))
                    .tracking(showsReply ? 0 : -0.9)
                    .frame(maxWidth:showsReply ? 320 : nil,alignment:showsReply ? .leading : .center)
                    .padding(.top,showsReply ? 0 : compact ? 16 : 40)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration:0.2),value:title)
                let subtitleText = Text(verbatim:subtitle)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration:0.2),value:subtitle)
                    .font(.body).lineSpacing(3).foregroundStyle(ink.opacity(0.73))
                    .multilineTextAlignment(showsReply ? .leading : .center)
                    .frame(maxWidth:readyToShare ? 350 : 320,alignment:showsReply ? .leading : .center)
                    .fixedSize(horizontal:false,vertical:true)
                Group {
                    if showsReply {
                        let reply = subtitleText
                            .privacySensitive()
                            .accessibilityIdentifier("session-reply")
                        if textSize.isAccessibilitySize {
                            reply
                        } else {
                            ViewThatFits(in:.vertical) {
                                reply
                                ScrollView { reply }.frame(maxWidth:320)
                            }
                            .frame(maxHeight:geo.size.height * 0.26)
                        }
                    } else {
                        subtitleText
                    }
                }.padding(.top,12)
                if live.streaming, !actionHintDismissed, !composing, live.ownerPrompt == nil,
                   title == "Listening", subtitle == GlideLive.listeningPrompt {
                    Text("“Open Clock and set a five-minute timer.”")
                        .font(.subheadline.italic()).foregroundStyle(ink.opacity(0.7))
                        .padding(.top,14)
                }
                if account.signedIn && account.skydiveAccessDenied && !account.busy &&
                    !live.active && reconnect == nil {
                    Link(
                        "See who can use Skydive",
                        destination: URL(string:"https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows")!
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight:44)
                }
                if let update = live.unreadUpdate {
                    Button(action:openLiveReply) {
                        Label(update.kind == .help ? "Review help request" : "Read latest reply",
                              systemImage:"envelope.badge.fill")
                    }.buttonStyle(.bordered).padding(.top,10)
                }
                if live.active && returnedFromSession && (!alwaysNotify || !live.bannersAvailable) {
                    Button("Not seeing notifications?") { showNotifications = true }
                        .font(.subheadline).padding(.top,8)
                }
                if !account.code.isEmpty {
                    Text(account.code).font(.title2.monospaced().bold()).privacySensitive().padding(.vertical,14)
                    Button {
                        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier:account.code]],
                            options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)])
                        copied = true
                        page = ApprovalPage(url:URL(string:"https://auth.openai.com/codex/device")!)
                    } label: {
                        Label("Copy code & open OpenAI",systemImage:"doc.on.doc")
                    }.buttonStyle(.borderedProminent)
                } else if account.busy || account.checkingAccess {
                    ProgressView().padding(.top,16)
                }
                if !live.active && !account.busy && reconnect == nil {
                    if homeIssue != nil {
                        if let detail = live.reconnectMessage {
                            Text(detail).font(.subheadline).foregroundStyle(.secondary).padding(.top, 14)
                        }
                        Text("Reconnecting won’t share your screen or microphone.")
                            .font(.footnote).foregroundStyle(ink.opacity(0.67))
                            .multilineTextAlignment(.center).padding(.top,16)
                    } else if !problem.isEmpty { Text(problem).foregroundStyle(.red).padding(.top,16) }
                    else if showVPNWarning {
                        VPNRecoveryActions(model:model, showCheckAgain: !prioritizeVPNCheck) {
                            model.clearVPNWarning()
                            model.localConnection.disconnect()
                            Task { await model.stop() }
                        }
                    }
                    else if let limit = live.sessionLimit, account.signedIn, !resumingSetup,
                            !account.checkingAccess, !needsInitialCheck, !account.needsAccessDecision,
                            !account.skydiveAccessDenied, !account.requiresAccessRecheck,
                            account.availability != .unavailable, cellularStep == nil, live.message.isEmpty {
                        SessionLimitBanner(limit: limit, dismiss: live.dismissLimit)
                            .padding(.top, 14)
                    }
                    else if !resumingSetup && !account.requiresAccessRecheck && !live.message.isEmpty && account.signedIn && !account.skydiveAccessDenied {
                        Text(live.message).font(.subheadline).foregroundStyle(.secondary).padding(.top,14)
                    }
                }
                Spacer(minLength:compact ? 16 : 40)
                if connectedBeforeSetup || resumingSetup {
                    Label("Your screen and microphone are off.",systemImage:"lock.fill")
                        .font(.footnote).foregroundStyle(ink.opacity(0.75)).padding(.bottom,20)
                }
                if live.speech.playing {
                    Button("Stop speaking") { live.speech.interrupt() }.frame(minHeight:44)
                }
                if live.active {
                    if live.streaming && live.ownerPrompt == nil {
                        SpeakRepliesSwitch(speech: live.speech, audioReady: live.audioReady,
                                           setEnabled: live.setSpokenReplies)
                    }
                    if live.speech.enabled { ReplyVolumeWarning() }
                    sessionControls
                } else {
                    if canStart && account.signedIn && !account.needsAccessDecision &&
                        !account.busy && !account.checkingAccess && !account.skydiveAccessDenied &&
                        !prioritizeVPNCheck && homeIssue == nil && recovery == .none && reconnect == nil {
                        Toggle(isOn: Binding(get: { live.speech.enabled }, set: { live.speech.setEnabled($0) })) {
                            Label("Speak replies", systemImage: "speaker.wave.2")
                        }
                        .accessibilityIdentifier("speakRepliesBeforeSharing")
                        .frame(maxWidth:340).padding(.bottom,16)
                    }
                    Button {
                        if prioritizeVPNCheck { model.checkVPNReachability() }
                        else if let reconnect {
                            SkyPhoneAnalytics.gate(.blocked, reason:.restoreCancelled)
                            startCancellation = startCancellation ?? .userCancelled
                            reconnect.cancel()
                        }
                        else if account.busy { login?.cancel() }
                        else { beginSharing(fromShortcut:false) }
                    } label: {
                        HStack(spacing:10) {
                            if account.showSessionHelp {
                                Image(systemName:"questionmark.circle").font(.title3.weight(.semibold))
                            } else if homeIssue != nil || prioritizeVPNCheck || account.skydiveAccessDenied {
                                Image(systemName:"arrow.clockwise").font(.title3.weight(.semibold))
                            } else if account.availability == .unavailable {
                                Image(systemName:"person.crop.circle").font(.title3.weight(.semibold))
                            } else if reconnect == nil && !account.busy && !account.needsAccessDecision && account.signedIn && canStart {
                                Image(systemName:"waveform").font(.title3.weight(.semibold))
                            }
                            Text(primaryTitle).font(.headline)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal,20).padding(.vertical,15)
                        .frame(maxWidth:.infinity,minHeight:60)
                        .background {
                            Capsule().fill(LinearGradient(colors:[Color(red:0.07,green:0.42,blue:0.92),blue,Color(red:0.18,green:0.23,blue:0.78)],
                                startPoint:.topLeading,endPoint:.bottomTrailing))
                                .overlay(Capsule().strokeBorder(.white.opacity(0.24),lineWidth:1))
                                .shadow(color:blue.opacity(0.20),radius:14,y:7)
                        }
                        .contentShape(Capsule())
                    }.buttonStyle(.plain).frame(maxWidth:380)
                    .disabled(account.checkingAccess || needsInitialCheck || (prioritizeVPNCheck && model.checkingVPN))
                    if prioritizeVPNCheck {
                        Button("Try anyway") { beginSharing(fromShortcut:false) }
                            .frame(minHeight:44)
                    } else if account.skydiveAccessDenied && !account.checkingAccess && !account.busy {
                        if account.showSessionHelp {
                            Button("Check access again") { Task { await recheckDeniedAccess() } }
                                .frame(minHeight:44)
                        }
                        Button("Switch ChatGPT account") {
                            SkyPhoneAnalytics.gate(.blocked, reason:.accessDenied)
                            confirmAccountSwitch = true
                        }.frame(minHeight:44)
                    } else if account.needsAccessDecision && !account.checkingAccess {
                        if account.availability == .unavailable {
                            Button("Check again") { Task { await checkAccess(.retry) } }
                                .frame(minHeight:44)
                        } else if account.requiresAccessRecheck || account.accessFailure == .unauthorized {
                            Button("Switch ChatGPT account") { confirmAccountSwitch = true }
                                .frame(minHeight:44)
                        } else {
                            Button("Continue without checking") {
                                account.continueWithoutCheck()
                                if !canStart { setup = true }
                            }.frame(minHeight:44)
                        }
                    }
                }
                if !live.active && choosingLogin {
                    Button("Sign in with a code instead") { startLogin(usingCode:true) }
                        .font(.subheadline).frame(minHeight:44).padding(.top,8)
                    if canStart {
                        Button("Test phone control") { localTest = true }.frame(minHeight:44)
                    }
                } else if offerSessionTest {
                    Button("Test phone control") { self.localTest = true }
                        .frame(minHeight:44)
                        .accessibilityIdentifier("session.testPhoneControl")
                } else if connectedBeforeSetup {
                    Button("Use a different account") { confirmAccountSwitch = true }.frame(minHeight:44)
                }
                if live.streaming {
                    Label(live.speech.speakerMuted ? "Sharing screen · Microphone paused" : "Sharing screen and microphone with OpenAI",systemImage:"dot.radiowaves.left.and.right")
                        .font(.caption).foregroundStyle(ink.opacity(0.75))
                        .frame(maxWidth:.infinity,alignment:.center).padding(.top,14)
                } else if homeIssue == nil && !live.active && account.signedIn && canStart && reconnect == nil && !account.skydiveAccessDenied && !account.needsAccessDecision {
                    if showAccessConfirmation && live.issue == nil && !showVPNWarning {
                        accessConfirmation.padding(.top,18).transition(.opacity)
                    } else if live.issue != nil || showVPNWarning {
                        Text(sharingDisclosure).font(.footnote).foregroundStyle(ink.opacity(0.67))
                            .multilineTextAlignment(.center).padding(.top,18)
                    }
                }
                Color.clear.frame(height:compact || readyToShare ? 12 : 30).accessibilityHidden(true)
            }.padding(.horizontal,24)
            if live.streaming {
                ScrollView { content.frame(minHeight:geo.size.height) }
                    .defaultScrollAnchor(.bottom).scrollBounceBehavior(.basedOnSize)
            } else if availableBuild != nil || offerSessionTest || choosingLogin || resumingSetup || connectedBeforeSetup || account.skydiveAccessDenied || account.needsAccessDecision || showVPNWarning || textSize.isAccessibilitySize || (UIDevice.current.userInterfaceIdiom == .pad && compact) {
                ScrollView { content.frame(minHeight:geo.size.height) }
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                content.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
        .safeAreaInset(edge:.bottom,spacing:0) {
            if live.streaming && live.ownerPrompt == nil {
                OwnerComposer(live:live,composing:$composing)
            }
        }
        .task(id: phase == .active && problem == CellularStartup.restoreHint) {
            guard phase == .active, problem == CellularStartup.restoreHint else { return }
            for _ in 0..<5 {
                let path = await CellularStartup.Path.sample()
                guard !Task.isCancelled, phase == .active, problem == CellularStartup.restoreHint else { return }
                if path == .wifi || path == .cellular { problem = ""; return }
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
            }
        }
        .onChange(of:live.streaming) { _, streaming in
            if !streaming { composing = false }
        }
        .coordinateSpace(name:"home")
        .onAppear {
            if HomeRouteTrace.enabled {
                model.localConnection.routeDiagnostic = { HomeRouteTrace.record($0) }
                traceHomeRoute("appear")
            }
        }
        .onChange(of:model.closing) { _, _ in traceHomeRoute("closingChanged") }
        .onChange(of:watchingHomeRoute) { _, _ in
            traceHomeRoute("eligibilityChanged")
        }
        .onChange(of:canRememberHomeRoute) { _, eligible in
            if !eligible { model.localConnection.forgetRoute() }
        }
        .task(id:phase == .active && watchingHomeRoute) {
            traceHomeRoute("task")
            guard phase == .active, watchingHomeRoute,
                  await model.localConnection.observeReturningRoute() else { return }
            guard !Task.isCancelled, watchingHomeRoute, !model.backgrounded,
                  UIApplication.shared.applicationState == .active else {
                traceHomeRoute("suppressed")
                return
            }
            traceHomeRoute("warning")
            phoneIssue = .routeChanged
        }
        .task(id: phase == .active && !live.active) {
            guard phase == .active, !live.active,
                  lastUpdateCheck.map({ Date().timeIntervalSince($0) >= 300 }) ?? true else { return }
            let result = try? await TestFlightUpdate.check(
                installed: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
            guard !Task.isCancelled else { return }
            lastUpdateCheck = Date()
            updateStatus = result
        }
        .task(id: phase == .active && !live.active && account.signedIn) {
            guard phase == .active, !live.active, account.signedIn else { return }
            live.speech.prepare()
            // Best effort. Never hold up pairing, authentication or a saved start.
            if !(await DDIPrefetch.isCached()), !Task.isCancelled {
                try? await DDIPrefetch.fetch()
            }
        }
        .task(id:account.availability) {
            guard account.availability == .available else {
                showAccessConfirmation = false
                return
            }
            withAnimation(reduceMotion ? nil : .spring(duration:0.3,bounce:0.18)) {
                showAccessConfirmation = true
            }
            AccessibilityNotification.Announcement("Skydive access confirmed").post()
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration:0.25)) {
                showAccessConfirmation = false
            }
        }
        .multilineTextAlignment(.center).foregroundStyle(ink).tint(blue)
        .background(LinearGradient(colors:[Color(red:0.88,green:0.94,blue:1),Color(red:0.98,green:0.99,blue:1)],startPoint:.top,endPoint:.bottom).ignoresSafeArea())
        .preferredColorScheme(.light)
        .accessibilityHidden(vpnChoice.presented || cellularStep != nil)
        .allowsHitTesting(!vpnChoice.presented && cellularStep == nil)
        .overlay {
            if let prompt = live.ownerPrompt {
                OwnerReview(live:live,prompt:prompt).id(prompt.id)
            } else if let cellularStep {
                CellularStartupView(step:cellularStep, working:reconnect != nil, message:cellularMessage,
                                    cancel:cancelCellularStartup, proceed:continueCellularStartup)
                    .task(id:cellularStep) {
                        // Do not hold a local screen session indefinitely if the
                        // owner walks away before turning data back on.
                        guard cellularStep == .resume else { return }
                        do { try await Task.sleep(for:.seconds(90)) } catch { return }
                        guard !Task.isCancelled, self.cellularStep == .resume else { return }
                        cancelCellularStartup()
                    }
            } else if vpnChoice.presented {
                NavigationStack {
                    VPNChoiceScreen(choice: vpnChoice, offerDownload: false)
                }
            }
        }
        .onChange(of: phase) { _, next in
            if next != .active {
                cellularPathRevision &+= 1
                model.endCellularRestart()
            }
            if next == .background {
                composing = false
                vpnChoice.resolve(.cancel)
                if cellularStep != nil { cancelCellularStartup() }
            }
        }
        .onDisappear {
            vpnChoice.resolve(.cancel)
            if cellularStep != nil { cancelCellularStartup() }
        }
        .sensoryFeedback(.impact(weight:.light,intensity:0.75),trigger:live.connected) { was, now in !was && now }
        .sensoryFeedback(.impact(weight:.medium,intensity:0.85),trigger:live.connected) { was, now in was && !now }
        .onOpenURL { url in
            if url == SkydiveAttributes.replyURL, live.ownerPrompt == nil { openLiveReply() }
        }
        .onChange(of:live.ownerPrompt?.id) { _, id in
            guard id != nil else { return }
            composing = false
            inbox.presented = false
            expandedReply = nil
            showNotifications = false
            settings = false
        }
        .onChange(of:live.active) { _, active in
            if !active {
                returnedFromSession = false
                if live.phoneDisconnected, account.signedIn {
                    phoneIssue = model.localConnection.status == .disconnected ? .routeChanged : .connection
                }
            }
        }
        .onChange(of:account.signedIn) { _, signedIn in
            if !signedIn {
                restoreFailed = false
                phoneIssue = nil
                inbox.presented = false
                inbox.clear()
                live.dismissLimit()
                live.clearSessionMessage()
                model.endCellularRestart()
            }
        }
        .sheet(isPresented:$inbox.presented) { ReplyHistory(live:live,inbox:inbox) }
        .sheet(isPresented:$showSignInDetails) {
            NavigationStack {
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        Text("SkyPhone is an unofficial app. OpenAI may ask you to approve Codex access.")
                        Text("SkyPhone checks your Skydive access and saves your sign-in in Keychain until you sign out.")
                        Text("Signing in doesn’t share your screen or turn on your microphone.")
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(24)
                }
                .navigationTitle("About sign-in").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { showSignInDetails = false } }
            }.presentationBackground(Color(uiColor:.systemBackground))
            .presentationDetents([.medium,.large])
        }
        .sheet(item:$expandedReply) { reply in
            NavigationStack {
                ScrollView {
                    Text(verbatim:reply.text).privacySensitive().multilineTextAlignment(.leading)
                        .frame(maxWidth:.infinity,alignment:.leading).padding()
                }.navigationTitle("SkyPhone").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { expandedReply = nil } }
                    .safeAreaInset(edge:.bottom) {
                        if live.active {
                            Button("Stop session") {
                                live.stop()
                                expandedReply = nil
                            }.padding()
                        }
                    }
            }.presentationDetents([.medium,.large])
        }
        .sheet(isPresented:$showNotifications) {
            NavigationStack {
                SessionNotifications()
                    .toolbar { Button("Done") { showNotifications = false } }
            }.presentationDetents([.medium,.large])
        }
        .sheet(isPresented:$settings) {
            SkydiveSettings(updateStatus: updateStatus, model: model, account: account, live: live, onVerified:rememberVerifiedRoute)
                .onDisappear { if !account.signedIn { problem = "" } }
        }
        .sheet(isPresented:$localTest) {
            PhoneTapCheck(model:model, onVerified:rememberVerifiedRoute)
        }
        .onChange(of:model.phoneReady) { _, ready in
            // A diagnostic can receive a frame before an interrupted tap tears down its route.
            if ready && !localTest && !settings && !reconnectOnOpen { phoneIssue = nil }
        }
        .sheet(isPresented:$setup,onDismiss:{
            finishingSetup = false
            // Raw readiness can precede verification after a foreground return.
            // Cancelling during that gap must leave Reconnect available.
            if recovery != .none || (model.phoneReady && (!reconnectOnOpen || verifiedReconnect)) {
                phoneIssue = nil
            }
            reconnectOnOpen = false
            verifiedReconnect = false
        }) {
            NavigationStack {
                if finishingSetup {
                    NotificationSetup { setup = false }
                } else {
                    PhoneSetup(model:model,continueToNotifications:account.signedIn ? { finishingSetup = true } : nil, reconnectOnOpen:reconnectOnOpen, onConnectionVerified: {
                        live.clearSharingTimeout()
                        verifiedReconnect = reconnectOnOpen
                        if verifiedReconnect { rememberVerifiedRoute() }
                    })
                }
            }
        }
        .onChange(of:account.browserURL) { _, url in
            page = url.map { ApprovalPage(url:$0) }
        }
        .onChange(of:account.busy) { _, busy in
            if !busy { page = nil }
        }
        .sheet(item:$page,onDismiss:{
            if account.browserURL != nil { login?.cancel() }
        }) { browser in
            ApprovalBrowser(url:browser.url).ignoresSafeArea()
        }
        .alert("Switch ChatGPT account?",isPresented:$confirmAccountSwitch) {
            Button("Sign out",role:.destructive) {
                do {
                    try account.logout()
                    shortcutConsent = false
                    problem = ""
                } catch {
                    problem = error.localizedDescription
                }
            }
            Button("Cancel",role:.cancel) {}
        } message: {
            Text("Sign out, then connect an account with access to Skydive on ChatGPT.")
        }
        .sheet(isPresented:$explainNotifications) {
            NavigationStack {
                NotificationSetup {
                    explainNotifications = false
                    resumeAfterNotifications = true
                }
            }
        }
        .alert("Allow sharing from the Start SkyPhone shortcut?",isPresented:$share) {
            Button("Start listening") { SkyPhoneAnalytics.gate(.consent); shortcutConsent = true; startSession() }
            Button("Cancel",role:.cancel) { SkyPhoneAnalytics.gate(.blocked, reason:.sharingCancelled) }
        } message: {
            Text("Each shortcut run asks you to approve screen sharing. Once approved, OpenAI receives your microphone and entire screen, including visible notifications, until you pause or stop.")
        }
        .onChange(of:SkydiveLaunch.shared.pending,initial:true) { _,_ in handleShortcut() }
        .onChange(of:phase,initial:true) { _, phase in
            if phase == .active {
                live.returnedToApp()
                SkyPhoneAnalytics.recordAppOpened()
                account.restoreIfNeeded()
                if needsInitialCheck && !account.checkingAccess {
                    Task {
                        guard needsInitialCheck else { return }
                        await checkAccess(.restored)
                    }
                }
            }
        }
        // SwiftUI may publish .inactive after the process has already
        // backgrounded. Request at UIKit's earlier edge when possible.
        // iOS may report a disconnect after the bounded return checks finish.
        // Only consume a remembered route when Home can show the warning.
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)
            .receive(on: DispatchQueue.main)) { note in
            guard phase == .active, watchingHomeRoute, !model.backgrounded,
                  UIApplication.shared.applicationState == .active,
                  let connection = note.object as? NEVPNConnection,
                  connection.status == .disconnected,
                  model.localConnection.status == .disconnected,
                  model.localConnection.returnedToDifferentRoute() else { return }
            traceHomeRoute("routeEventWarning")
            phoneIssue = .routeChanged
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            if model.pairing { model.prepareForSettings() }
        }
        .onChange(of:phase) { _, phase in
            traceHomeRoute("phase")
            if phase == .background {
                resumeAfterNotifications = false
                if canRememberHomeRoute {
                    model.localConnection.rememberRoute()
                }
                returnedFromSession = live.streaming
                if reconnect != nil && startCancellation == nil {
                    startCancellation = .backgrounded
                    if cellularStep == nil && !live.active && problem.isEmpty && recovery == .none {
                        problem = "Start interrupted. Keep SkyPhone open and tap Start sharing again."
                    }
                }
                reconnect?.cancel()
                live.background(true)
            }
            if phase == .active {
                account.restoreIfNeeded()
                if model.chatGPTUnreachable { model.checkVPNReachability() }
            }
            if phase == .inactive && model.pairing {
                model.prepareForSettings()
            } else {
                model.sceneChanged(isBackground:phase == .background, streamingAudio:live.streaming)
            }
            if phase == .active { handleShortcut() }
        }
        // iOS can return the permission result before the scene becomes active.
        .onChange(of:resumeAfterNotifications && phase == .active) { _, ready in
            guard ready else { return }
            resumeAfterNotifications = false
            startSession(checkNotifications:false)
        }
    }
}

private struct SkydiveSettings: View {
    let updateStatus: TestFlightUpdate.Status?
    let model: ProbeModel
    let account: GlideAccount
    let live: GlideLive
    let onVerified: () -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("skydive.shareConsent.v2") private var shortcutConsent = false
    @State private var confirmSignOut = false
    @State private var enteringReviewCode = false
    @State private var incorrectReviewCode = false
    @State private var reviewCode = ""
    private let configuredReviewCode = Bundle.main.object(forInfoDictionaryKey: "SkyPhoneReviewCode") as? String ?? ""

    @State private var logoutError = false
    @State private var destination: Destination?
    @AppStorage("glide.connectedOnce") private var returning = false

    @ViewBuilder private var buildStatus: some View {
        switch updateStatus {
        case .latest:
            HStack(spacing: 4) {
                Image(systemName: "checkmark").font(.caption2.bold())
                Text("Latest")
            }
            .foregroundStyle(.secondary)
        case .update:
            HStack(spacing: 4) {
                Text("Update")
                Image(systemName: "arrow.up.right").font(.caption2.bold())
            }
            .foregroundStyle(Color.accentColor)
        case nil:
            EmptyView()
        }
    }

    private enum Destination: String, Identifiable {
        case phone, usage, reviewerDemo, tapCheck, guide
        var id: String { rawValue }
    }

    private func settingLabel(_ title: String, icon: String, color: Color, disclosure: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            Text(title).foregroundStyle(.primary)
            Spacer(minLength: 0)
            if disclosure {
                Image(systemName: "chevron.right")
                    .font(.footnote.bold())
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    var body: some View {
        NavigationStack {
            Form {
                if live.streaming {
                    Section {
                        Label("Sharing screen and microphone with OpenAI",systemImage:"dot.radiowaves.left.and.right")
                    }
                }
                Section {
                    Button { destination = .phone } label: {
                        settingLabel("Phone control", icon: "iphone", color: .blue, disclosure: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(live.active || account.skydiveAccessDenied || account.needsAccessDecision ||
                              account.needsInitialCheck(returning:returning))
                    Button { destination = .guide } label: {
                        settingLabel("How to share your screen", icon: "rectangle.on.rectangle", color: .blue, disclosure: true)
                    }.buttonStyle(.plain)
                    NavigationLink {
                        Form {
                            Section("Set up the Action Button") {
                                Text("1. Open iPhone Settings and choose Action Button.")
                                Text("2. Swipe to Shortcut, then tap Choose a Shortcut.")
                                Text("3. Search for Start SkyPhone and select it.")
                            }
                            Section {
                                Text("Press and hold the Action Button to open SkyPhone. Unlock your iPhone if asked.")
                                Text("Once set up, this starts sharing your screen and microphone with OpenAI. The shortcut asks for confirmation the first time.")
                            }
                        }.navigationTitle("Action Button")
                    } label: {
                        settingLabel("Action Button", icon: "button.vertical.left.press", color: .indigo)
                    }
                    Button { destination = .usage } label: {
                        settingLabel("Usage & history", icon: "chart.bar.fill", color: .teal, disclosure: true)
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("General")
                } footer: {
                    if live.active {
                        Text("Stop the session to use phone control, run device tests, or sign out.")
                    }
                }
                Section {
                    NavigationLink { SessionNotifications() } label: {
                        settingLabel("Notifications", icon: "bell.fill", color: .red)
                    }
                    NavigationLink { MicrophoneCheck() } label: {
                        settingLabel("Test microphone", icon: "mic.fill", color: .pink)
                    }
                    .disabled(live.active)
                    Button { destination = .tapCheck } label: {
                        settingLabel("Test phone control", icon: "iphone.gen3.radiowaves.left.and.right", color: .blue, disclosure: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(live.active)
                } header: {
                    Text("Device checks")
                } footer: {
                    Text("Test screen capture and one tap inside SkyPhone over the local VPN. No ChatGPT session is started.")
                }
                Section("Clipboard") {
                    Text("To paste longer text or emoji, SkyPhone saves what you copied briefly on this iPhone. It tries to put it back unless you copy something new.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Advanced") {
                    NavigationLink {
                        TrojanSettings {
                            if model.chatGPTUnreachable { model.checkVPNReachability() }
                            if account.signedIn && account.needsAccessDecision {
                                Task { _ = await account.checkAccess() }
                            }
                        }
                    } label: {
                        settingLabel("Automatic proxy", icon: "network", color: .teal)
                    }
                    .disabled(live.active || account.busy || account.checkingAccess)
                }
                if account.signedIn {
                    if shortcutConsent {
                        Section {
                            Button("Ask next time I use the shortcut") { shortcutConsent = false }
                        } footer: {
                            Text("This only affects the Start SkyPhone shortcut. You still approve screen sharing each time.")
                        }
                    }
                    Section {
                        Button("Sign out",role:.destructive) { confirmSignOut = true }
                            .disabled(live.active)
                    }
                }
                if !configuredReviewCode.isEmpty && !account.signedIn {
                    Section("Help") {
                        Button("Enter review code") {
                            reviewCode = ""
                            enteringReviewCode = true
                        }
                    }
                }
                Section {
                    Link(destination: SetupJourney.troubleshootingGuide) {
                        settingLabel("Troubleshooting", icon: "questionmark.circle.fill", color: .blue)
                    }
                    if let endpoint = SendFeedback.endpoint {
                        NavigationLink {
                            SendFeedback(endpoint: endpoint, pairingSummary: model.pairingSummary)
                        } label: {
                            settingLabel("Send Feedback", icon: "bubble.left.fill", color: .indigo)
                        }
                    }
                }
                Section {
                    let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—"
                    let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "—"
                    VStack(spacing: 5) {
                        Link(destination: URL(string: "https://skyphone.anandxyz.chatgpt.site/")!) {
                            HStack(spacing: 6) {
                                Image("SkydiveMark").resizable().frame(width: 18, height: 18)
                                Text("SkyPhone").fontWeight(.semibold)
                                Image(systemName: "arrow.up.right").font(.caption2.bold())
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("SkyPhone website")
                        Link(destination: TestFlightUpdate.invitation) {
                            let versionText = Text("Version \(version) · Build \(build)")
                                .foregroundStyle(.secondary)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) { versionText; buildStatus }
                                    .fixedSize(horizontal: true, vertical: false)
                                VStack(spacing: 4) { versionText; buildStatus }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityHint("Opens SkyPhone in TestFlight")
                        Text("An unofficial client for personal use.")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background {
                LinearGradient(colors: [.blue.opacity(0.11), .clear], startPoint: .top, endPoint: .center)
                    .background(Color(uiColor: .systemGroupedBackground))
                    .ignoresSafeArea()
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
            .sheet(item:$destination) { item in
                switch item {
                case .phone:
                    NavigationStack {
                        PhoneSetup(model:model, onConnectionVerified: {
                            live.clearSharingTimeout()
                            onVerified()
                        })
                    }
                case .usage: RunDetails(diagnostics:live.diagnostics,account:account)
                case .reviewerDemo: ReviewerDemo(model:model)
                case .tapCheck: PhoneTapCheck(model: model, onVerified: onVerified)
                case .guide: SharingGuide()
                }
            }
            .alert("Enter review code",isPresented:$enteringReviewCode) {
                SecureField("Review code",text:$reviewCode)
                    .keyboardType(.asciiCapable)
                Button("Open demo") {
                    if reviewCode.trimmingCharacters(in:.whitespacesAndNewlines) == configuredReviewCode {
                        destination = .reviewerDemo
                    } else {
                        incorrectReviewCode = true
                    }
                    reviewCode = ""
                }
                Button("Cancel",role:.cancel) { reviewCode = "" }
            }
            .alert("Incorrect review code",isPresented:$incorrectReviewCode) {
                Button("OK",role:.cancel) {}
            }
            .confirmationDialog("Sign out of SkyPhone?",isPresented:$confirmSignOut,titleVisibility:.visible) {
                Button("Sign out",role:.destructive) {
                    do { try account.logout(); shortcutConsent = false; dismiss() }
                    catch { logoutError = true }
                }
            }
            .alert("Couldn’t sign out",isPresented:$logoutError) {
                Button("OK",role:.cancel) {}
            } message: { Text("Unlock your iPhone and try again.") }
        }
        .multilineTextAlignment(.leading)
    }
}

private struct RunDetails: View {
    let diagnostics: GlideDiagnostics
    let account: GlideAccount
    @State private var usage: AccountUsage?
    @State private var loading = true
    @State private var measuring = true
    @State private var history: [GlideReport] = []
    @State private var selected = 0
    @State private var confirmDelete = false

    private func label(_ index: Int) -> String {
        let stamp = history[index].startedAt?.formatted(date:.abbreviated,time:.standard) ?? "Earlier run"
        return index == 0 ? "Latest · " + stamp : stamp
    }
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                if account.signedIn {
                    Section("Account usage") {
                        if let usage {
                            ForEach(usage.windows.indices,id:\.self) { i in
                                let window = usage.windows[i]
                                VStack(alignment:.leading,spacing:5) {
                                    LabeledContent(window.label,value:window.remaining + " left")
                                    ProgressView(value:100-window.used_percent,total:100)
                                    Text("Resets " + Date(timeIntervalSince1970:Double(window.reset_at)).formatted(date:.abbreviated,time:.shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } else if loading { ProgressView() }
                        else { Text("Account limits unavailable. Pull down to retry.") }
                    }
                }
                if history.indices.contains(selected) {
                    let run = history[selected]
                    Section("Session history") {
                        Picker("Run",selection:$selected) {
                            ForEach(history.indices,id:\.self) { i in Text(label(i)).tag(i) }
                        }.pickerStyle(.navigationLink)
                        if let build = run.build { LabeledContent("Build",value:build) }
                        LabeledContent("Actions delivered",value:String(run.accepted))
                        LabeledContent("Commands declined",value:String(run.declined))
                        let helps = run.actions.filter { $0.notice == .help }
                        if let last = helps.last {
                            let resumed = run.actions.contains { $0.atMs > last.atMs && $0.result == .accepted }
                            LabeledContent("Help shown",value:String(helps.count))
                            LabeledContent("Input after last Help",value:resumed ? "Yes" : "None")
                        }
                        if let last = run.performance?.lastInputMs {
                            LabeledContent("Time after last input",value:String(format:"%.1f s",Double(max(0,run.durationMs-last))/1000))
                        }
                        if let timeouts = run.performance?.navigationTimeouts {
                            LabeledContent("Screen update timeouts",value:String(timeouts))
                        }
                    }

                    Section {
                        LabeledContent("Time sharing",value:"\(run.sharingMs/1000) s")
                        if let changes = run.usageChange, !changes.isEmpty {
                            ForEach(changes.indices,id:\.self) { i in
                                let change = changes[i]
                                let label = change.seconds == 604800 ? "Weekly" : "\(change.seconds/3600) hour"
                                LabeledContent(label,value:change.points == 0 ? "No visible change" : String(format:"%.2f%% used",change.points))
                            }
                        } else if measuring && selected == 0 { Text("Checking account change…").foregroundStyle(.secondary) }
                        else { Text("No comparable usage readings yet.").foregroundStyle(.secondary) }
                    } header: { Text("Estimated usage") }
                    footer: { Text("Based on account changes during the run. Other sessions, rounding and delayed updates can affect this estimate.") }

                    if let perf = run.performance {
                        Section {
                            if let span = perf.inputSpanMs {
                                LabeledContent("First to last input",value:String(format:"%.2f s",Double(span)/1000))
                            }
                            if let frames = perf.navigationFrames, frames > 0 {
                                LabeledContent("Screen update after navigation",value:"\((perf.navigationDelayMs ?? 0)/frames) ms avg")
                            }
                            if let packets = perf.audioPackets {
                                LabeledContent("Audio packets sent",value:String(packets))
                                LabeledContent("Video packets sent",value:String(perf.videoPackets ?? 0))
                                if let signal = perf.signalDetected {
                                    LabeledContent("WebRTC signal",value:signal ? "Detected" : "Silent")
                                }
                                if let signal = perf.microphoneSignal {
                                    LabeledContent("Microphone signal",value:signal ? "Detected" : "Silent")
                                }
                                if let count = perf.audioRestarts {
                                    LabeledContent("Microphone retries",value:String(count))
                                }
                            }
                            if let taps = perf.tapFrames, taps > 0 {
                                LabeledContent("Screen update after tap",value:"\((perf.tapDelayMs ?? 0)/taps) ms avg")
                            }
                            if let moving = perf.movingFrames {
                                LabeledContent("Moving frames held back",value:String(moving))
                            }
                            if let hits = perf.settleLimitHits {
                                LabeledContent("Scroll waits reaching 2 seconds",value:String(hits))
                            }
                            LabeledContent("Stale commands blocked",value:String(run.actions.filter { $0.result == .oldView }.count))
                            LabeledContent("Command batches",value:String(perf.batches))
                            LabeledContent("Waiting for frames",value:"\(perf.frameWaitMs) ms")
                            LabeledContent("Wait commands",value:String(format:"%.2f s",Double(perf.sleepMs)/1000))
                            LabeledContent("Average frame processing",value:"\(perf.renderMs/max(1,perf.rendered)) ms")
                            LabeledContent("Duplicate frames skipped",value:String(perf.skipped))
                        } header: { Text("Performance") }
                        footer: { Text("Frame processing includes resizing and duplicate checks. Input timing excludes startup and the final voice reply.") }
                    }
                    Section("Session") {
                        LabeledContent("End reason",value:run.end?.rawValue ?? "Incomplete report")
                        if let code = run.serviceCode {
                            LabeledContent("Service error",value:code)
                            if let matched = run.errorReferencesLastReply {
                                LabeledContent("Error references last reply",value:matched ? "Yes" : "No")
                            }
                            if let ms = run.errorAfterReplyMs {
                                LabeledContent(ms < 0 ? "Error before reply" : "Error after reply",value:"\(abs(ms)) ms")
                            }
                            if let ms = run.errorQueueMs { LabeledContent("Error queued",value:"\(ms) ms") }
                        }
                        LabeledContent("Duration",value:"\(run.durationMs/1000) s")
                        if let ms = run.phoneSetupMs { LabeledContent("Phone setup",value:"\(ms) ms") }
                        if let ms = run.firstSoundMs { LabeledContent("Start to first sound",value:"\(ms) ms") }
                        if let ms = run.connectionMs { LabeledContent("Live connection",value:"\(ms) ms") }
                        LabeledContent("Audio interruptions",value:String(run.interruptions))
                        LabeledContent("Screen frames per second",value:String(format:"%.1f",run.fps))
                        LabeledContent("Average frame age",value:"\(run.meanFrameAgeMs) ms")
                        LabeledContent("Control stalls",value:String(run.stalls))
                    }
                    Section("Timeline · newest first") {
                        if run.omitted > 0 { Text("\(run.omitted) earlier events omitted") }
                        ForEach(run.actions.indices.reversed(),id:\.self) { i in
                            let action = run.actions[i]
                            RunEventRow(action:action)
                        }
                    }
                    Section {
                        Button("Delete history",role:.destructive) { confirmDelete = true }
                            .confirmationDialog("Delete all local session reports?",isPresented:$confirmDelete,titleVisibility:.visible) {
                                Button("Delete all reports",role:.destructive) {
                                    do { try diagnostics.delete(); dismiss() } catch { failed = true }
                                }
                            }
                        if failed { Text("Couldn’t delete the report.") }
                    } footer: {
                        Text("The last 20 runs stay on this iPhone. Reports contain timing and action categories, never screenshots, audio, typed text or replies.")
                    }
                } else {
                    Text("No report yet. Your next live session will save a report here.")
                }
            }
            .navigationTitle("Usage & history")
            .task {
                history = diagnostics.history()
                usage = await account.usage()
                loading = false
                await diagnostics.waitForUsage()
                history = diagnostics.history()
                measuring = false
            }
            .refreshable { usage = await account.usage() }
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct RunEventRow: View {
    let action: GlideReport.Action
    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Text(action.notice?.rawValue.capitalized ?? action.kind.rawValue.capitalized)
                    .font(.subheadline.weight(.medium))
                if let scroll = action.scroll { Text(scroll.rawValue).font(.caption) }
                Spacer()
                Text(String(format:"%.2f s",Double(action.atMs)/1000)).monospacedDigit()
            }
            if action.notice == nil {
                Text("\(action.resultLabel) · \(action.durationMs) ms")
                if let link = action.link { Text(link.label) }
                if let pickup = action.pickupMs, let service = action.serviceMs {
                    Text("Pickup \(pickup) ms · App service \(service) ms")
                }
                if let ms = action.screenMs { Text("Screen updated in \(ms) ms") }
                if action.timedOut == true { Text("Screen update timed out").foregroundStyle(.orange) }
                if let delay = action.queueMs, delay > 0 { Text("Queued for \(delay) ms") }
            }
        }.font(.caption).foregroundStyle(.secondary)
    }
}

private extension DiscoveryIssue {
    var phoneTestGuidance: String {
        switch self {
        case .verificationFailed:
            "SkyPhone found your iPhone but couldn’t verify the connection. Keep your iPhone unlocked and tap Run test while connected to Wi-Fi."
        case .verificationRejected:
            "Your iPhone rejected the saved pairing. Open Phone control in SkyPhone Settings to pair again."
        case .noResponse:
            "Your iPhone didn’t respond. Check Wi-Fi and Developer Mode, then tap Run test."
        case .localNetworkDenied:
            "Turn on Local Network for SkyPhone in Settings, then tap Run test."
        case .browserStopped, .vpnDisconnected:
            guidance
        }
    }
}

private struct PhoneTapCheck: View {
    @State private var vpnChoice = VPNChoice(.tap)
    @AppStorage(PhoneSetupRecovery.key) private var recovery = PhoneSetupRecovery.none
    @AppStorage("glide.lastPhone") private var lastPhone: String?
    let model: ProbeModel
    var onVerified: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var target = ProbeTargetControl()
    @State private var running = false
    @State private var passed = false
    @State private var status = ""
    @State private var interrupted = false
    @State private var restoreTask: Task<Void, Error>?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    ProbeTargetButton(control: target, activated: passed, usesBloom: true) {
                        if running { model.testTargetActivated() }
                    }
                    .frame(width: 148, height: 148)
                    .overlay(alignment: .bottomTrailing) {
                        if passed {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 42))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .green)
                                .transition(.scale.combined(with: .opacity))
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.3), value: passed)
                    VStack(spacing: 8) {
                        Text(passed ? "Test passed" : "Check screen and touch")
                            .font(.title.bold())
                        if !passed && (running || status.isEmpty) {
                            Text(running ? "SkyPhone reads this code automatically. There’s nothing to enter."
                                         : "Keep your iPhone upright. SkyPhone will tap the logo once. Don’t tap it yourself.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    // Keep the challenge legible for screen verification.
                    if running && !passed {
                        Text(model.challenge)
                            .font(.system(size: 30, weight: .bold, design: .monospaced))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .padding(.vertical, 12).padding(.horizontal, 14)
                            .background(.background, in: RoundedRectangle(cornerRadius: 16))
                    }
                    if !status.isEmpty {
                        Text(status).accessibilityIdentifier("settings.tapResult")
                    }
                }
                .padding(24)
                .padding(.top, 36)
                .multilineTextAlignment(.center)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    Text("Screen capture stays on this iPhone. This test uses the local VPN without starting ChatGPT.")
                        .foregroundStyle(.secondary).font(.footnote)
                    Button {
                        passed = false
                        interrupted = false
                        running = true
                    } label: {
                        Text(running ? "Testing…" : model.closing ? "Finishing…" : (passed ? "Run again" : "Run test"))
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 56)
                            .foregroundStyle(.white)
                            .background(Color(red: 0.14, green: 0.35, blue: 0.88), in: RoundedRectangle(cornerRadius: 20))
                    }
                    .opacity(running || model.closing || phase != .active ? 0.6 : 1)
                    .disabled(running || model.closing || phase != .active)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .multilineTextAlignment(.center)
                .background(Color(uiColor: .systemBackground))
            }
            .background(LinearGradient(colors: [.cyan.opacity(0.12), .blue.opacity(0.06), .clear],
                                        startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle("Test phone control")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(running) }
            .inlineVPNChoice(vpnChoice)
        }
        .interactiveDismissDisabled(running)
        .onChange(of: phase) { _, next in
            if running && next != .active {
                interrupted = true
                restoreTask?.cancel()
                model.cancelSelfTap()
            }
        }
        .onDisappear { if running { model.cancelSelfTap() } }
        .task(id: running) {
            if running { await check() }
        }
    }

    private func check() async {
        enum TapCheckError: Error { case noFrame }
        defer { running = false }
        guard !model.closing else {
            status = "The previous connection is closing. Try again in a moment."
            return
        }
        guard !model.testing, !model.pairing, model.agentRun?.active != true else {
            status = "Finish the current session before testing."
            return
        }
        SkyPhoneAnalytics.tapCheck("started")
        defer { SkyPhoneAnalytics.tapCheck(passed ? "verified" : (interrupted ? "interrupted" : "failed")) }
        let verificationPhone = lastPhone
        let previousStart = model.localConnection.manualStartGeneration
        status = "Connecting to this iPhone…"
        do {
            guard !interrupted, phase == .active, !Task.isCancelled else { throw CancellationError() }
            let restore = Task { @MainActor in
                try await model.restorePhone(confirmSwitch:vpnChoice.confirm)
            }
            restoreTask = restore
            defer { restoreTask = nil }
            try await withTaskCancellationHandler {
                try await restore.value
            } onCancel: { restore.cancel() }
            try Task.checkCancellation()
            // Only retry a missing marker, which fails before input submission.
            // A newly delivered frame can still contain the previous sheet.
            let testedSession = model.session?.id
            let challenge = model.challenge
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            for attempt in 0..<3 {
                let start = Date()
                for _ in 0..<40 {
                    if interrupted || ContinuousClock.now >= deadline ||
                        (model.latestFrame?.metadata.receivedAt ?? .distantPast) > start { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard !interrupted, phase == .active, !Task.isCancelled,
                      model.challenge == challenge else { throw CancellationError() }
                guard ContinuousClock.now < deadline,
                      let received = model.latestFrame?.metadata.receivedAt, received > start else {
                    throw TapCheckError.noFrame
                }
                status = "Checking screen and touch…"
                model.runSelfTap(target: target)
                while model.testing && !interrupted && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard !interrupted, !Task.isCancelled else { throw CancellationError() }
                guard !model.testing, !model.selfTapPassed, attempt < 2,
                      model.lastSelfTapBlocker == "markerNotFound" else { break }
            }
            if model.testing {
                status = "The check timed out. No tap was verified."
            } else if model.selfTapPassed {
                // A voluntary test can resolve the same phone's failed verification.
                // Never dismiss a newer pairing or VPN request.
                if let verificationPhone, lastPhone == verificationPhone,
                   let testedSession, model.session?.id == testedSession,
                   model.session?.device.id.rawValue == verificationPhone,
                   model.challenge == challenge, phase == .active, !model.closing {
                    if recovery == .verification { recovery = .none }
                    if recovery == .none { onVerified() }
                }
                passed = true
                status = "Screen and touch verified inside SkyPhone. Other apps haven’t been tested."
            } else if model.lastSelfTapBlocker == "markerNotFound" {
                status = "Couldn’t read the test code. No tap was sent. Try again."
            } else {
                status = model.lastSelfTapBlocker == nil ? "Couldn’t verify a tap. Try again." : model.message
            }
        } catch where interrupted || error is CancellationError {
            status = "Check interrupted. Keep SkyPhone open and try again."
        } catch TapCheckError.noFrame {
            status = "No new screen image arrived. Keep SkyPhone open and try again."
        } catch let issue as DiscoveryIssue {
            status = issue.phoneTestGuidance
        } catch {
            status = "Couldn’t connect. Check Phone control and try again."
        }
        model.cancelSelfTap()
        if !model.closing { await model.stop() }
        // A successful tap hands a working route to Start sharing. Never
        // tear down a reused route or a profile restored on cold launch.
        if !passed && model.localConnection.manualStartGeneration != previousStart {
            model.clearVPNWarning()
            model.localConnection.disconnect()
        }
    }
}

struct SessionLimitBanner: View {
    let limit: SessionLimit
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "clock").foregroundStyle(.secondary).padding(.top, 13)
            Text(limit.message).font(.subheadline).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true).padding(.vertical, 12)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.footnote.bold()).frame(width: 44, height: 44)
            }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
        }
        .padding(.leading, 14)
        .background(.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
    }
}
