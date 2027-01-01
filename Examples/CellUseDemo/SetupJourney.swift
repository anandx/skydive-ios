import Foundation

/// One presentation of the setup sheet. Only fixed labels cross the analytics boundary.
@MainActor
final class SetupJourney {
    // The session handle exists before the native tunnel or display opens.
    // Only retain a fixed stage, never the error text or an endpoint.
    enum StartupPhase: String, CaseIterable {
        case verifyingPairing, openingTunnel, discoveringServices, preparingDeveloperServices
        case capturingScreenshot, startingDisplay, ready, unknown

        var guidance: String {
            switch self {
            case .verifyingPairing, .openingTunnel:
                "Your pairing is saved. SkyPhone couldn’t finish opening the secure connection. Keep Wi-Fi on, unlock this iPhone and tap Try again."
            case .discoveringServices, .preparingDeveloperServices:
                "Your pairing is saved. SkyPhone couldn’t start the developer services. Keep this iPhone unlocked and tap Try again."
            case .capturingScreenshot, .startingDisplay, .ready:
                "Your pairing is saved. Screen and touch setup stopped before the first image arrived. Unlock this iPhone and tap Try again."
            case .unknown:
                "Your pairing is saved. Phone control stopped before the first image arrived. Keep Wi-Fi on, unlock this iPhone and tap Try again."
            }
        }
    }

    enum ConnectionSource: String {
        case saved, newPairing, preparation

        var discoveryFailure: Reason {
            switch self {
            case .saved: .savedPairingNotFound
            case .newPairing: .newPairingNotFound
            case .preparation: .discoveryStalled
            }
        }
    }

    enum Step: String {
        case entered = "Phone Setup Started"
        case mode = "Developer Mode Discovery Started"
        case visible = "Developer Mode Discovery Visible"
        case continued = "Developer Mode Continue Tapped"
        case vpn = "VPN Connection Started"
        case connected = "VPN Connected"
        case choose = "Phone Selection Viewed"
        case pair = "Pairing Screen Viewed"
        case pairing = "Pairing Started"
        case advertising = "Pairing Advertising"
        case approval = "Pairing Approval Requested"
        case peer = "Pairing Peer Connected"
        case saving = "Pairing Saving"
        case saved = "Pairing Saved"
        case finding = "Phone Connection Started"
        case locating = "Phone Check Discovery"
        case opening = "Phone Check Connection"
        case firstFrame = "Phone Check First Frame"
        case freshFrame = "Phone Check Fresh Frame"
        case touch = "Phone Check Touch"
        case controlGate = "Phone Check Controls"
        case prepare = "Phone Preparation Started"
        case connectingImage = "Preparation Connecting"
        case checkingImage = "Preparation Checking"
        case download = "Preparation Download"
        case verify = "Preparation Verification"
        case identifiers = "Preparation Device Check"
        case signing = "Preparation Apple Signing"
        case transfer = "Preparation Transfer"
        case confirm = "Preparation Confirmation"
        case controls = "Preparation Controls"
        case ready = "Phone Setup Completed"
    }

    enum Reason: String {
        case discoveryUnavailable, discoveryNotVisible, developerModeDisabled, vpnFailed
        case networkUnavailable, localNetworkDenied, busy, advertisingTimeout, pairingTimeout
        case pairingRejected, incorrectCode, needsPairing, corruptRecord, authenticationFailed
        case pairingFailed, deviceLocked, imageRequired, imageIncompatible, preparationFailed
        case mediaFailed, phoneUnreachable, backgroundDenied, backgroundExpired, connectionLost, secureConnectionFailed
        case deviceOffline
        case downloadFailed, verificationFailed, signingFailed, transferFailed, confirmationFailed
        case savedPairingNotFound, newPairingNotFound
        case discoveryStalled, connectionStalled, firstFrameStalled, staleFrame, touchStalled, controlsStalled
        case deviceCheckFailed, controlsFailed, imageCheckFailed
    }

    // Stable support references. Never derive a reference from a device or account.
    private(set) var supportID: String?
    static let troubleshootingGuide = URL(string: "https://skyphone.anandxyz.chatgpt.site/troubleshooting.html")!

    // Only the fixed support code belongs in the link. Diagnostics stay in the report.
    var troubleshootingURL: URL? {
        supportID.flatMap { URL(string: Self.troubleshootingGuide.absoluteString + "#" + $0.lowercased()) }
    }
    static func reference(_ reason: Reason) -> String {
        switch reason {
        case .vpnFailed: "VPN-01"
        case .networkUnavailable: "NET-01"
        case .localNetworkDenied: "NET-02"
        case .developerModeDisabled, .discoveryUnavailable, .discoveryNotVisible: "DEV-01"
        case .backgroundDenied, .backgroundExpired, .advertisingTimeout, .pairingTimeout: "PAIR-01"
        case .pairingFailed, .pairingRejected, .incorrectCode, .needsPairing, .corruptRecord, .authenticationFailed: "PAIR-02"
        case .savedPairingNotFound, .newPairingNotFound, .discoveryStalled, .phoneUnreachable, .deviceOffline: "FIND-01"
        case .connectionStalled, .connectionLost, .secureConnectionFailed: "LINK-01"
        case .deviceLocked, .busy: "PHONE-01"
        case .downloadFailed, .verificationFailed, .signingFailed, .transferFailed, .confirmationFailed, .imageRequired, .imageIncompatible, .imageCheckFailed, .deviceCheckFailed, .preparationFailed: "PREP-01"
        case .mediaFailed, .firstFrameStalled, .staleFrame, .touchStalled, .controlsStalled, .controlsFailed: "CTRL-01"
        }
    }

    enum Recovery: String {
        case discoveryHelpExpanded, pairingModeMissing, wifiRestored
        case pairingRetryRequested, discoveryRetry, macHelp, retryAfterHelp, pairAgain, restartPairing
        case cellularOffered, cellularOfflineRetry, cellularWiFiRetry
        case cellularRetryAppeared, cellularRetryTapped, cellularRouteUnconfirmed, cellularStillOnline, cellularRouteLost
        case retry, openSettings, checkWithoutDownload, preparePhone
    }

    // One foreground round trip for the challenge that was visible on departure.
    // Backgrounding is observable. Which app opened is not.
    struct Handoff {
        enum Event: String { case leftBeforeAdvertising, leftForApproval, returnedBeforePeer, returnedAfterPeer, returnedExpired, returnedEnded }
        private var away = false
        private(set) var offerHelp = false

        mutating func leave(waitingForPeer: Bool, starting: Bool = false) -> Event? {
            guard (waitingForPeer || starting), !away else { return nil }
            away = true
            return waitingForPeer ? .leftForApproval : .leftBeforeAdvertising
        }

        mutating func resume(waitingForPeer: Bool, reachedPeer: Bool, expired: Bool) -> Event? {
            guard away else { return nil }
            away = false
            offerHelp = waitingForPeer && !reachedPeer && !expired
            if reachedPeer { return .returnedAfterPeer }
            if expired { return .returnedExpired }
            return offerHelp ? .returnedBeforePeer : .returnedEnded
        }
    }

    enum Execution: String { case granted, fallback, expired }
    // A Wi-Fi path hint is neither a probe of the local tunnel nor proof of
    // Bonjour visibility. It can trigger one discovery retry, never a VPN switch.
    struct WiFiRecovery {
        enum Path: String, Sendable { case unknown, unavailable, available }
        var path: Path = .unknown
        // A usable Wi-Fi path is distinct from the Wi-Fi switch being on.
        // Only advise the owner. A path change must never start a saved retry.
        var verificationHint: (title: String, detail: String) {
            switch path {
            case .unavailable:
                ("Join a Wi-Fi network", "Your pairing is saved. In Settings → Wi-Fi, join a network. Return to SkyPhone and tap Try again.")
            case .unknown:
                ("Check Wi-Fi", "Your pairing is saved. Check that you’re connected to a Wi-Fi network, then tap Try again.")
            case .available:
                ("Try your saved pairing", "Wi-Fi is connected. Keep your iPhone unlocked and tap Try again.")
            }
        }

        private var waiting = false
        private var retried = false

        mutating func shouldRetry(failedDiscovery: Bool, canResume: Bool) -> Bool {
            guard failedDiscovery, !retried else { waiting = false; return false }
            if path == .unavailable { waiting = true }
            guard waiting, path == .available, canResume else { return false }
            retried = true
            waiting = false
            return true
        }
    }

    enum Signal {
        case wifi(WiFiRecovery.Path)
        case execution(Execution)
        case handoff(Handoff.Event)
        case step(Step), blocked(Reason), recovery(Recovery), exited, background, resumed
        var name: String {
            switch self {
            case .wifi: "Setup Wi-Fi Path"
            case .execution: "Pairing Background Work"
            case .handoff: "Pairing Handoff"
            case .step(let step): step.rawValue
            case .blocked: "Setup Blocked"
            case .recovery: "Setup Recovery"
            case .exited: "Setup Exited"
            case .background: "Setup Backgrounded"
            case .resumed: "Setup Resumed"
            }
        }
        var reason: String? {
            switch self {
            case .wifi(let path): path.rawValue
            case .execution(let event): event.rawValue
            case .handoff(let event): event.rawValue
            case .blocked(let reason): reason.rawValue
            case .recovery(let action): action.rawValue
            default: nil
            }
        }
    }

    private let emit: @MainActor (Signal, Step, Int, TimeInterval) -> Void
    private var recent: [String] = []
    var summary: String? { recent.isEmpty ? nil : recent.joined(separator:" • ") }
    private var started: TimeInterval?
    private var last: Step = .entered
    private var attempt = 0
    private var ended = false
    private var awaySince: TimeInterval?

    init(emit: @escaping @MainActor (Signal, Step, Int, TimeInterval) -> Void) {
        self.emit = emit
    }

    func start(returning: Bool) {
        guard started == nil, !returning else { return }
        started = ProcessInfo.processInfo.systemUptime
        record(.step(.entered))
    }

    func record(_ signal: Signal) {
        if case .blocked(let reason) = signal { supportID = Self.reference(reason) }
        if case .step = signal { supportID = nil }
        guard let started, !ended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - started
        var detail = signal.reason ?? signal.name
        switch signal {
        case .step(let step):
            if step == .pairing {
                attempt += 1
                detail += " #\(attempt)"
            }
            last = step
            ended = step == .ready
        case .exited: ended = true
        case .background:
            guard awaySince == nil else { return }
            awaySince = now
        case .resumed:
            guard let since = awaySince else { return }
            detail += " after \(Int(now - since))s"
            awaySince = nil
        default: break
        }
        recent.append("\(Int(elapsed))s \(detail)")
        if recent.count > 60 { recent.removeFirst() }
        emit(signal, last, attempt, elapsed)
    }
}
