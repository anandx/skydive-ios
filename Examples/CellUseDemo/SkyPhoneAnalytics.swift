import Foundation
import DeviceHubTransport
import Mixpanel
import PhoneProbeCore

@MainActor
enum SkyPhoneAnalytics {
    enum Event: String {
        case pairingProgress = "Pairing Progress"
        case pairingFailed = "Pairing Failed"
        case afterPairing = "Post Pairing Blocked"
        case appOpened = "App Opened"
        case onboarding = "Onboarding Started"
        case signInPrompt = "Sign In Prompt Viewed"
        case login = "Sign In Started"
        case signedIn = "Sign In Completed"
        case share = "Sharing Prompt Viewed"
        case consent = "Sharing Accepted"
        case start = "Session Start Requested"
        case microphone = "Microphone Permission Requested"
        case allowed = "Microphone Allowed"
        case blocked = "Setup Blocked"
        case sessionStarted = "Live Session Started"
        case sessionConnected = "Live Session Connected"
        case firstFramePublished = "First Live Frame Published"
        case firstPhoneAction = "First Phone Action Accepted"
        case sessionEnded = "Live Session Ended"
    }

    private static let token = Bundle.main.object(forInfoDictionaryKey: "SkyPhoneMixpanelToken") as? String ?? ""
    private static let region = Bundle.main.object(forInfoDictionaryKey: "SkyPhoneMixpanelRegion") as? String ?? ""
    #if targetEnvironment(simulator)
    private static let runtime = "simulator"
    #else
    private static let runtime = "device"
    #endif
    private static let servers = [
        "US": "https://api.mixpanel.com",
        "EU": "https://api-eu.mixpanel.com",
        "IN": "https://api-in.mixpanel.com"
    ]
    private static var client: MixpanelInstance?
    private static var recordedOpen = false

    private static var isConfigured: Bool {
        Bundle.main.bundleIdentifier == "com.anandx.skyphone" &&
            token.range(of: "^[0-9a-fA-F]{32}$", options: .regularExpression) != nil &&
            servers[region] != nil
    }

    // Keep measuring the first session across launches, without enrolling upgrades
    // that had already finished setup before this instrumentation shipped.
    private static let pendingKey = "skyphone.onboardingPending"

    static func recordAppOpened() {
        guard isConfigured, !recordedOpen else { return }
        recordedOpen = true
        send(.appOpened, flush: true)
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey:"glide.connectedOnce"), defaults.object(forKey:pendingKey) == nil {
            defaults.set(true, forKey:pendingKey)
            send(.onboarding, flush:true)
        }
    }

    enum Gate: String {
        case signInCancelled, signInFailed, accessDenied, sharingCancelled, microphoneDenied
        case restoreFailed, restoreCancelled, screenUnavailable
    }

    static func gate(_ event: Event, reason: Gate? = nil, codeLogin: Bool? = nil) {
        guard isConfigured, UserDefaults.standard.bool(forKey:pendingKey) else { return }
        var properties: Properties = [:]
        if let reason { properties["setup_reason"] = reason.rawValue }
        if let codeLogin { properties["sign_in_method"] = codeLogin ? "code" : "browser" }
        send(event, properties:properties, flush:reason != nil)
    }

    // One short-lived correlation key per explicit start, never persisted or used as identity.
    @MainActor
    struct SessionAttempt {
        enum Path: String { case standard, cellularResume }
        enum Exit: String {
            case userCancelled, backgrounded, vpnDismissed, inactiveTimeout, eligibilityChanged
            case restoreInterrupted, restoreFailed, cellularRecovery, screenUnavailable
        }
        private var published = false

        mutating func framePublished(elapsed: TimeInterval) {
            guard !published else { return }
            published = true
            trackSessionMilestone(.firstFramePublished, elapsed:elapsed, attempt:self)
        }

        let properties: Properties

        init(_ path: Path) {
            properties = [
                "attempt_id": UUID().uuidString,
                "start_path": path.rawValue,
                "onboarding_pending": UserDefaults.standard.bool(forKey: pendingKey)
            ]
            send(name: "Session Start Attempted", properties: properties, flush: false)
        }

        func interrupted(_ reason: Exit) {
            var fields = properties
            fields["start_exit"] = reason.rawValue
            send(name: "Session Start Interrupted", properties: fields, flush: true)
        }
    }

    static func denialRechecked(_ result: GlideAccount.DenialCheck, failure: SkydiveAvailability.Failure?) {
        var properties: Properties = ["recheck_result":result.rawValue]
        if result == .unknown, let failure { properties["access_failure"] = failure.rawValue }
        send(name:"Session Access Rechecked",properties:properties,flush:true)
    }

    enum AccessSource: String { case browser, code, restored, retry }

    static func accessChecked(_ result: SkydiveAvailability, source: AccessSource,
                              failure: SkydiveAvailability.Failure?, after403: Bool) {
        var properties: Properties = [
            "access_result":result.rawValue, "check_source":source.rawValue, "after_session_403":after403
        ]
        if result == .unknown, let failure { properties["access_failure"] = failure.rawValue }
        send(name:"Skydive Access Checked",properties:properties,flush:true)
    }

    static func setup(_ signal: SetupJourney.Signal, step: SetupJourney.Step, attempt: Int, elapsed: TimeInterval) {
        var properties: Properties = [
            "setup_step": step.rawValue, "pairing_attempt": attempt, "elapsed_seconds": elapsed
        ]
        if case .blocked(let reason) = signal { properties["support_id"] = SetupJourney.reference(reason) }
        if let reason = signal.reason { properties["setup_reason"] = reason }
        let flush: Bool = switch signal {
        case .step(.entered), .step(.approval), .step(.saved), .step(.ready), .blocked, .exited, .background: true
        default: false
        }
        send(name:signal.name, properties:properties, flush:flush)
    }

    static func track(_ event: Event, attempt: SessionAttempt? = nil) {
        send(event, properties: attempt?.properties ?? [:])
    }

    static func phoneCheck(_ timing: PhoneCheckTiming, outcome: PhoneCheckTiming.Outcome,
                           end: ContinuousClock.Instant) {
        var properties: Properties = ["outcome": outcome.rawValue, "last_stage": String(describing: timing.stage)]
        for (key, value) in timing.milliseconds(at: end) { properties[key] = value }
        send(name:"Phone Check Result", properties:properties, flush:true)
    }

    static func startupInterrupted(_ phase: SetupJourney.StartupPhase, shared: Bool) {
        send(name:"Phone Startup Interrupted", properties:["startup_phase":phase.rawValue,
                                                          "existing_route":shared], flush:true)
    }

    static func tapCheck(_ outcome: String) {
        send(name:"Local Tap Check", properties:["outcome":outcome], flush:true)
    }

    static func prefetch(_ outcome: String) {
        send(name:"Developer Image Prefetch", properties:["outcome":outcome], flush:true)
    }

    static func vpnChoice(_ outcome: String, source: String) {
        send(name:"Phone VPN Choice", properties:["outcome":outcome, "vpn_source":source], flush:true)
    }

    static func vpnReachability(before: ChatGPTReachability.Result, after: ChatGPTReachability.Result, recheck: Bool) {
        send(name:"Phone VPN Reachability", properties:[
            "before":before.rawValue, "after":after.rawValue, "recheck":recheck
        ], flush:true)
    }

    static func vpnRoute(shared: Bool) {
        send(name:"Phone VPN Route", properties:["existing_route":shared], flush:true)
    }

    static func discovery(_ outcome: String, restarted: Bool) {
        send(name:"Phone Discovery Result", properties:["outcome":outcome, "restarted":restarted], flush:true)
    }

    static func downloadFailed(_ failure: DDIDownloadFailure) {
        var properties: Properties = [
            "file": failure.file, "mirror": failure.mirror, "attempt": failure.attempt,
            "duration_ms": failure.duration_ms, "error": failure.error
        ]
        if let status = failure.http_status { properties["http_status"] = status }
        send(name:"Developer Image Download Attempt Failed", properties:properties, flush:true)
    }

    static func trackPairing(_ attempt: PairingAttempt, backgrounded: Bool, detail: PairSetupFailure? = nil,
                             backgroundSeconds: Int? = nil, remainingSeconds: Int? = nil, shortLease: Bool = false) {
        var properties: Properties = [
            "phase": attempt.phase.rawValue,
            "elapsed_seconds": attempt.elapsed(),
            "backgrounded": backgrounded
        ]
        properties["pair_background_source"] = attempt.failure == .backgroundDenied ? "denied" :
            attempt.continuedProcessingGranted ? "continued" : shortLease ? "shortLease" : "none"
        if let source = attempt.cancellationSource { properties["pair_cancel_source"] = source.rawValue }
        if let failure = attempt.failure { properties["reason"] = failure.rawValue }
        if let backgroundSeconds { properties["pair_background_seconds"] = backgroundSeconds }
        if let remainingSeconds { properties["pair_background_remaining_seconds"] = remainingSeconds }
        if let detail {
            properties["pair_setup_stage"] = detail.stage.rawValue
            properties["pair_setup_reason"] = detail.reason.rawValue
        }
        // A saved pairing remains a success even when the subsequent connection fails.
        let event: Event = attempt.failure == nil ? .pairingProgress :
            (attempt.phase == .saved ? .afterPairing : .pairingFailed)
        send(event, properties:properties, flush:attempt.failure != nil)
    }

    private static func addRequestTiming(_ trace: SessionConnection?, to properties: inout Properties) {
        guard let trace, let seconds = trace.requestSeconds else { return }
        properties["realtime_request_ms"] = Int((seconds * 1000).rounded())
        properties["realtime_request_count"] = trace.requestCount
    }

    static func trackSessionMilestone(_ event: Event, elapsed: TimeInterval, attempt: SessionAttempt?, trace: SessionConnection? = nil) {
        var properties = attempt?.properties ?? [:]
        properties["elapsed_seconds"] = elapsed
        addRequestTiming(trace, to:&properties)
        send(event, properties: properties)
        if event == .firstPhoneAction && isConfigured {
            UserDefaults.standard.set(false, forKey:pendingKey)
        }
    }

    static func phoneRecovery(_ stage: String, attempt: Int, elapsed: TimeInterval) {
        send(name:"Live Phone Recovery", properties:[
            "stage":stage, "attempt":attempt, "elapsed_ms":Int(max(0, elapsed) * 1000)
        ], flush:false)
    }

    static func endSession(_ end: GlideReport.End, attempt: SessionAttempt?, connected: Bool, firstActionAccepted: Bool,
                           serviceCode: GlideReport.ServiceCode?, metrics: [String:Int], duration: TimeInterval,
                           trace: SessionConnection?, ice: Int?, channel: Int?, possibleVPNConflict: Bool) {
        var properties: Properties = [
            "end_reason": end.rawValue,
            "connected": connected,
            "first_action_accepted": firstActionAccepted,
            "duration_seconds": Int(duration.rounded())
        ]
        if let attempt { properties.merge(attempt.properties) { current, _ in current } }
        if let serviceCode { properties["service_error_code"] = serviceCode.rawValue }
        if let trace {
            addRequestTiming(trace, to:&properties)
            properties["failure_stage"] = trace.stage.rawValue
            properties["possible_vpn_conflict"] = possibleVPNConflict
            if let value = trace.httpStatus { properties["http_status"] = value }
            for (key,value) in trace.forbiddenProperties { properties[key] = value }
            if let value = trace.networkCode { properties["url_error_code"] = value }
            if let value = trace.audioCode { properties["audio_error_code"] = value }
            if let ice { properties["ice_state"] = ice }
            if let channel { properties["channel_state"] = channel }
        }
        for (key, value) in metrics { properties[key] = value }
        send(.sessionEnded, properties:properties, flush:true)
    }

    private static func send(_ event: Event, properties: Properties = [:], flush: Bool = false) {
        send(name:event.rawValue, properties:properties, flush:flush)
    }

    private static func send(name: String, properties: Properties, flush: Bool) {
        guard isConfigured, let server = servers[region] else { return }
        let instance: MixpanelInstance
        if let client {
            instance = client
        } else {
            instance = Mixpanel.initialize(options: MixpanelOptions(
                token: token,
                flushInterval: 15,
                trackAutomaticEvents: false,
                useUniqueDistinctId: false,
                serverURL: server
            ))
            client = instance
        }
        guard !instance.hasOptedOutTracking() else { return }
        var eventProperties = properties
        eventProperties["runtime"] = runtime
        instance.track(event: name, properties: eventProperties)
        if flush { instance.flush() }
    }
}
