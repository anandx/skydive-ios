import AppIntents

// Both targets need this intent so Control Center can open the containing app.
// Keep it separate from StartSkydiveIntent, which requests a sharing session.
enum SkyPhoneDestination: String, AppEnum {
    case skyPhone

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Destination"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .skyPhone: "SkyPhone"
    ]
}

struct OpenSkyPhoneIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open SkyPhone"
    static let description = IntentDescription("Open SkyPhone without starting a sharing session.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @Parameter(title: "Destination", default: .skyPhone)
    var target: SkyPhoneDestination

    func perform() async throws -> some IntentResult {
        .result()
    }
}
