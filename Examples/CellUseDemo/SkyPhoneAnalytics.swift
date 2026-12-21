import Foundation
import Mixpanel

@MainActor
enum SkyPhoneAnalytics {
    enum Event: String {
        case appOpened = "App Opened"
        case setupCompleted = "Phone Setup Completed"
        case sessionStarted = "Live Session Started"
        case sessionConnected = "Live Session Connected"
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

    static func recordAppOpened() {
        guard isConfigured, !recordedOpen else { return }
        recordedOpen = true
        send(.appOpened, flush: true)
    }

    static func track(_ event: Event) {
        send(event)
    }

    static func trackSessionMilestone(_ event: Event, elapsed: TimeInterval) {
        send(event, properties: ["elapsed_seconds": elapsed])
    }

    static func endSession(_ end: GlideReport.End, connected: Bool, firstActionAccepted: Bool, duration: TimeInterval) {
        send(.sessionEnded, properties: [
            "end_reason": end.rawValue,
            "connected": connected,
            "first_action_accepted": firstActionAccepted,
            "duration_seconds": Int(duration.rounded())
        ], flush: true)
    }

    private static func send(_ event: Event, properties: Properties = [:], flush: Bool = false) {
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
                serverURL: server,
                excludeProperties: [
                    "$os", "$os_version", "$manufacturer", "$model",
                    "$screen_width", "$screen_height", "$radio", "$carrier",
                    "$wifi", "$bluetooth_enabled", "$bluetooth_version"
                ]
            ))
            instance.useIPAddressForGeoLocation = false
            if instance.hasOptedOutTracking() { instance.optInTracking() }
            client = instance
        }
        var eventProperties = properties
        eventProperties["runtime"] = runtime
        instance.track(event: event.rawValue, properties: eventProperties)
        if flush { instance.flush() }
    }
}
