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
            XCTAssertTrue(app.staticTexts["VPN configuration"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Continue"].exists)
            XCTAssertFalse(app.staticTexts["Turn on Developer Mode"].exists)
            XCTAssertFalse(app.buttons["Start pairing"].exists)
        }
        openFirstRunSetup()
        app.buttons["Close"].tap()
        openFirstRunSetup()
        app.buttons["Close"].tap()
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testVPNChoice() throws {
        continueAfterFailure = false
        let bundle = try XCTUnwrap(Bundle(for: Self.self).object(forInfoDictionaryKey: "DiscoveryAppID") as? String)
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-simulateSetupVPN", "-simulateVPNConflict", "-simulateDiscoveryDenied"]
        app.launch()
        for label in ["Settings", "Phone control", "Continue"] {
            XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 10))
            app.buttons[label].tap()
        }
        let connect = app.buttons["Connect and continue"]
        XCTAssertTrue(connect.waitForExistence(timeout: 6))
        XCTAssertTrue(app.navigationBars["Phone setup"].buttons["vpnChoiceCancel"].exists)
        XCTAssertTrue(app.staticTexts["If you use another VPN"].exists)
        XCTAssertFalse(app.staticTexts["Setting up SkyPhone"].exists)
        XCTAssertFalse(app.buttons["Keep my VPN"].exists)
        XCTAssertFalse(app.switches["Download setup files first"].exists)
        XCTAssertFalse(app.staticTexts["Already using Shadowrocket?"].exists)
        XCTAssertFalse(app.buttons["Open SkyPhone Settings"].exists)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.lifetime = .keepAlways
        add(preview)
        app.buttons["I need my current VPN"].tap()
        XCTAssertTrue(app.staticTexts["Already using Shadowrocket?"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["vpnMissingRouteHelp"].exists)
        XCTAssertFalse(connect.exists)
        app.buttons["vpnChoiceBack"].tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 3))
        app.buttons["vpnChoiceCancel"].tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Open SkyPhone Settings"].exists)
        app.buttons["Continue"].tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 6))
        connect.tap()
        XCTAssertTrue(app.buttons["Open SkyPhone Settings"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testDiscoveryDenialOffersSettingsWithoutManualExpansion() throws {
        continueAfterFailure = false
        let bundle = try XCTUnwrap(Bundle(for: Self.self).object(forInfoDictionaryKey: "DiscoveryAppID") as? String)
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-simulateSetupVPN", "-simulateDiscoveryDenied"]
        app.launch()
        for label in ["Settings", "Phone control", "Continue"] {
            XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 10))
            app.buttons[label].tap()
        }
        XCTAssertTrue(app.buttons["Open SkyPhone Settings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Connect and continue"].exists)
        XCTAssertFalse(app.staticTexts["If you use another VPN"].exists)
        XCTAssertTrue(app.staticTexts["Allow Local Network"].exists)
        XCTAssertFalse(app.buttons["Continue"].exists)
        XCTAssertFalse(app.buttons["Try again"].exists)
        app.buttons["Need help?"].tap()
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Developer Mode help"].exists)
        app.buttons["Try again"].tap()
        XCTAssertTrue(app.buttons["Open SkyPhone Settings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Start pairing"].exists)
    }

    @MainActor
    func testMissingSettingRetriesAndShowsNetworkHelp() throws {
        continueAfterFailure = false
        let bundle = try XCTUnwrap(Bundle(for: Self.self).object(forInfoDictionaryKey: "DiscoveryAppID") as? String)
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-simulateSetupVPN"]
        app.launch()
        func tap(_ label: String) {
            let button = app.buttons[label]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.tap()
        }
        tap("Settings")
        tap("Phone control")
        tap("Continue")
        let help = "Developer Mode not showing?"
        let retry = "Try showing Developer Mode again"
        XCTAssertTrue(app.buttons[help].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons[retry].exists)
        XCTAssertFalse(app.buttons["Still missing?"].exists)
        tap(help)
        XCTAssertTrue(app.buttons[retry].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Check Settings again"].waitForExistence(timeout: 5))
        let retryPath = NSPredicate(format: "label CONTAINS %@", "Reopen Settings → Privacy & Security → Developer Mode")
        XCTAssertTrue(app.staticTexts.matching(retryPath).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Optional Mac setup"].exists)
        tap(help)
        XCTAssertTrue(app.buttons[retry].waitForNonExistence(timeout: 5))
        tap(help)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons[retry])
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 25), .completed)
        tap(retry)
        tap("Report setup issue")
        let details = app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@ AND label CONTAINS %@", "discoveryHelpExpanded", "discoveryRetry")).firstMatch
        XCTAssertTrue(details.waitForExistence(timeout:5))
        let send = app.buttons["Send setup report"]
        // A compact screen presents the report at half height with lazy form rows.
        for _ in 0..<3 where !send.exists { app.swipeUp() }
        XCTAssertTrue(send.waitForExistence(timeout:5))
        XCTAssertTrue(send.isEnabled)
        app.navigationBars["Review setup report"].buttons["Close"].tap()
        tap("Still missing?")
        XCTAssertTrue(app.staticTexts["Optional Mac setup"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Start pairing in Xcode"].exists)
        let network = app.staticTexts["Check this iPhone first"]
        XCTAssertTrue(network.exists)
        XCTAssertLessThan(network.frame.minY, app.staticTexts["Optional Mac setup"].frame.minY)
        XCTAssertTrue(app.staticTexts["Check Wi-Fi"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Allow Local Network access"].exists)
        tap("Try again on this iPhone")
        XCTAssertTrue(app.staticTexts["Check Wi-Fi"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Still missing?"].exists)
        XCTAssertFalse(app.staticTexts["Your pairing code"].exists)
        tap("Continue")
        XCTAssertTrue(app.staticTexts["Approve in Settings"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Privacy & Security → Developer Mode"].exists)
        XCTAssertFalse(app.staticTexts["Your pairing code"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format:"label MATCHES %@", "^[0-9]{6}$")).firstMatch.exists)
        XCTAssertTrue(app.buttons["Pairing help"].exists)
        XCTAssertFalse(app.buttons["Restart pairing"].exists)
        XCTAssertFalse(app.staticTexts["VPN configuration"].exists)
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
        // Requires a previously approved tunnel profile on the test device.
        if app.staticTexts["VPN configuration"].waitForExistence(timeout: 2) {
            tap(app.buttons["Continue"])
        }
        let spring = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = spring.alerts.firstMatch
        if alert.buttons["Allow"].waitForExistence(timeout: 3),
           alert.label.localizedCaseInsensitiveContains("local network") {
            alert.buttons["Allow"].tap()
        }
        XCTAssertTrue(app.buttons["Developer Mode not showing?"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Your pairing code"].exists)
        settings.activate()
        XCTAssertTrue(host.waitForExistence(timeout: 22))
        app.activate()
        tap(app.buttons["Developer Mode not showing?"])
        XCTAssertTrue(app.buttons["Still missing?"].waitForExistence(timeout: 5))
        settings.activate()
        XCTAssertTrue(host.waitForExistence(timeout: 22))
        app.activate()
        tap(app.buttons["Close"])
        settings.activate()
        XCTAssertTrue(host.waitForNonExistence(timeout: 10))
    }
}
