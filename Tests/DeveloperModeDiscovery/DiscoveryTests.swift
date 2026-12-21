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
            XCTAssertTrue(app.buttons["Show Developer Mode"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Developer Mode is on"].exists)
            XCTAssertFalse(app.staticTexts["VPN configuration"].exists)
            XCTAssertFalse(app.buttons["Continue"].exists)
            XCTAssertFalse(app.buttons["Start pairing"].exists)
        }
        openFirstRunSetup()
        app.buttons["Developer Mode is on"].tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["VPN configuration"].exists)
        app.buttons["Close"].tap()
        openFirstRunSetup()
        app.buttons["Close"].tap()
    }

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
            .matching(NSPredicate(format: "label CONTAINS[c] 'Pair with Skydive'")).firstMatch
        XCTAssertFalse(host.exists, "Stop any existing Skydive pairing first.")

        app.launch()
        func tap(_ button: XCUIElement) {
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.tap()
        }
        tap(app.buttons["Settings"])
        tap(app.buttons["Phone control"])
        tap(app.buttons["Show Developer Mode"])
        let spring = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = spring.alerts.firstMatch
        if alert.buttons["Allow"].waitForExistence(timeout: 3),
           alert.label.localizedCaseInsensitiveContains("local network") {
            alert.buttons["Allow"].tap()
        }
        let ready = app.staticTexts["Check Developer Mode"]
        XCTAssertTrue(ready.waitForExistence(timeout: 22))
        XCTAssertFalse(app.staticTexts["Your pairing code"].exists)
        tap(app.buttons["Retry discovery"])
        XCTAssertTrue(ready.waitForExistence(timeout: 22))
        settings.activate()
        XCTAssertTrue(host.waitForExistence(timeout: 8))
        app.activate()
        tap(app.buttons["Cancel"])
        settings.activate()
        XCTAssertTrue(host.waitForNonExistence(timeout: 10))
    }
}
