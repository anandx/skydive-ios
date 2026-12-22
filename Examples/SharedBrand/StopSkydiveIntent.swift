import AppIntents

// The Live Activity button runs this in the app's process, without opening it.
struct StopSkydiveIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop SkyPhone"
    static let description = IntentDescription("End the current SkyPhone session.")
    static let isDiscoverable = false
    @MainActor static var stop: () -> Void = {}

    @MainActor func perform() async throws -> some IntentResult {
        Self.stop()
        return .result()
    }
}
