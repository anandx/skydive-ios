import XCTest

// Physical device, English UI, fresh app data, Developer Mode already on.
// Only reads Settings. Never change the switch or accept a pairing here.
final class DiscoveryTests: XCTestCase {
    // Also runs in Simulator. Stops before the system VPN prompt.
    @MainActor
    func testFirstRunBeforeVPN() throws {
        continueAfterFailure = false
        let bundle = try XCTUnwrap(Bundle(for: Self.self).object(forInfoDictionaryKey: "DiscoveryAppID") as? String)
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        app.buttons["Settings"].tap()
        func openFirstRunSetup() {
            let phoneControl = app.buttons["Phone control"]
            XCTAssertTrue(phoneControl.waitForExistence(timeout: 5))
            phoneControl.tap()
            XCTAssertTrue(app.buttons["Developer Mode missing?"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Continue"].exists)
            XCTAssertFalse(app.buttons["Developer Mode is on"].exists)
            XCTAssertFalse(app.buttons["Show me how"].exists)
            XCTAssertFalse(app.staticTexts["VPN configuration"].exists)
            XCTAssertTrue(app.staticTexts["Return to SkyPhone"].exists)
            XCTAssertFalse(app.buttons["Start pairing"].exists)
        }
        openFirstRunSetup()
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["VPN configuration"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        openFirstRunSetup()
        app.buttons["Close"].tap()
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testMissingSettingRetriesAndShowsNetworkHelp() throws {
        continueAfterFailure = false
        let bundle = try XCTUnwrap(Bundle(for: Self.self).object(forInfoDictionaryKey: "DiscoveryAppID") as? String)
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launch()
        func tap(_ label: String) {
            let button = app.buttons[label]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.tap()
        }
        tap("Settings")
        tap("Phone control")
        tap("Developer Mode missing?")
        XCTAssertTrue(app.staticTexts["Check Settings again"].waitForExistence(timeout: 5))
        let retryPath = NSPredicate(format: "label CONTAINS %@", "Reopen Settings → Privacy & Security → Developer Mode")
        XCTAssertTrue(app.staticTexts.matching(retryPath).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Try using a Mac"].exists)
        tap("Report setup issue")
        let send = app.buttons["Send setup report"]
        XCTAssertTrue(send.waitForExistence(timeout:5))
        XCTAssertTrue(send.isEnabled)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@", "discoveryRetry")).firstMatch.exists)
        app.navigationBars["Review setup report"].buttons["Close"].tap()
        tap("Still missing?")
        XCTAssertTrue(app.staticTexts["Try using a Mac"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Start pairing in Xcode"].exists)
        XCTAssertTrue(app.staticTexts["No Mac?"].exists)
        XCTAssertTrue(app.staticTexts["Check Wi-Fi"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Allow Local Network access"].exists)
        tap("Try again on this iPhone")
        XCTAssertTrue(app.staticTexts["Check Wi-Fi"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Still missing?"].exists)
        XCTAssertFalse(app.staticTexts["Your pairing code"].exists)
        tap("Continue")
        XCTAssertTrue(app.staticTexts["VPN configuration"].waitForExistence(timeout: 5))
    }

    #endif

    @MainActor
    func testDiscovery() throws {
        continueAfterFailure = false
        let bundle = try XCTUnwrap(Bundle(for: Self.self).object(forInfoDictionaryKey: "DiscoveryAppID") as? String)
        let app = XCUIApplication(bundleIdentifier: bundle)
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        app.terminate()
        settings.activate()

        func openRow(_ item: XCUIElement) {
            for _ in 0..<12 {
                if item.exists && item.isHittable {
                    item.tap()
                    return
                }
                settings.swipeUp()
            }
            XCTFail("Settings row did not become visible.")
        }
        if !settings.switches["Developer Mode"].exists {
            if !settings.staticTexts["Developer Mode"].exists {
                openRow(settings.staticTexts["Privacy & Security"])
            }
            openRow(settings.staticTexts["Developer Mode"])
        }
        XCTAssertTrue(settings.switches["Developer Mode"].waitForExistence(timeout: 3))
        let host = settings.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] 'Pair with SkyPhone'")).firstMatch
        XCTAssertFalse(host.exists, "Stop any existing SkyPhone pairing first.")

        app.launch()
        func tap(_ button: XCUIElement) {
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.tap()
        }
        tap(app.buttons["Settings"])
        tap(app.buttons["Phone control"])
        let spring = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = spring.alerts.firstMatch
        if alert.buttons["Allow"].waitForExistence(timeout: 3),
           alert.label.localizedCaseInsensitiveContains("local network") {
            alert.buttons["Allow"].tap()
        }
        XCTAssertTrue(app.buttons["Continue"].exists)
        XCTAssertFalse(app.staticTexts["Your pairing code"].exists)
        settings.activate()
        XCTAssertTrue(host.waitForExistence(timeout: 22))
        app.activate()
        tap(app.buttons["Developer Mode missing?"])
        XCTAssertTrue(app.buttons["Still missing?"].waitForExistence(timeout: 5))
        settings.activate()
        XCTAssertTrue(host.waitForExistence(timeout: 22))
        app.activate()
        tap(app.buttons["Close"])
        settings.activate()
        XCTAssertTrue(host.waitForNonExistence(timeout: 10))
    }
}
