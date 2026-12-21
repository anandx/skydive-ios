import Foundation

/// One presentation of the setup sheet. Only fixed labels cross the analytics boundary.
@MainActor
final class SetupJourney {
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
        case code = "Pairing Code Issued"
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
        case networkUnavailable, localNetworkDenied, busy, codeTimeout, pairingTimeout
        case pairingRejected, incorrectCode, needsPairing, corruptRecord, authenticationFailed
        case pairingFailed, deviceLocked, imageRequired, imageIncompatible, preparationFailed
        case mediaFailed, phoneUnreachable, backgroundExpired, connectionLost, secureConnectionFailed
        case deviceOffline
        case downloadFailed, verificationFailed, signingFailed, transferFailed, confirmationFailed
        case savedPairingNotFound, newPairingNotFound
        case discoveryStalled, connectionStalled, firstFrameStalled, staleFrame, touchStalled, controlsStalled
        case deviceCheckFailed, controlsFailed, imageCheckFailed
    }

    enum Recovery: String {
        case pairingHelp, automaticCodeRefresh, discoveryRetry, macHelp, retryAfterHelp, pairAgain, restartPairing
        case retry, openSettings, checkWithoutDownload, preparePhone
    }

    enum Signal {
        case step(Step), blocked(Reason), recovery(Recovery), exited, background, resumed
        var name: String {
            switch self {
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
