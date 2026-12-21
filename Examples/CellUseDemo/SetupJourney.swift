import Foundation

/// One presentation of the setup sheet. Only fixed labels cross the analytics boundary.
@MainActor
final class SetupJourney {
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
        case prepare = "Phone Preparation Started"
        case ready = "Phone Setup Completed"
    }

    enum Reason: String {
        case discoveryUnavailable, discoveryNotVisible, developerModeDisabled, vpnFailed
        case networkUnavailable, localNetworkDenied, busy, codeTimeout, pairingTimeout
        case pairingRejected, incorrectCode, needsPairing, corruptRecord, authenticationFailed
        case pairingFailed, deviceLocked, imageRequired, imageIncompatible, preparationFailed
        case mediaFailed, phoneUnreachable
    }

    enum Recovery: String {
        case discoveryRetry, macHelp, retryAfterHelp, pairAgain, restartPairing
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
    private var started: TimeInterval?
    private var last: Step = .entered
    private var attempt = 0
    private var ended = false
    private var away = false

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
        switch signal {
        case .step(let step):
            if step == .pairing { attempt += 1 }
            last = step
            ended = step == .ready
        case .exited: ended = true
        case .background:
            guard !away else { return }
            away = true
        case .resumed:
            guard away else { return }
            away = false
        default: break
        }
        emit(signal, last, attempt, ProcessInfo.processInfo.systemUptime - started)
    }
}
