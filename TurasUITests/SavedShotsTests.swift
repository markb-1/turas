import XCTest

/// Screenshots of the Saved tab for review (attachments): the tabs on the
/// timeline, the empty Saved tab, the stop view and route focus headers
/// before and after starring, the Saved list with a route and two stops,
/// its Edit mode, and the starred pins on the bus timeline. In light, dark
/// and at the largest text size. No assertions beyond the waits, so the same
/// file shoots an older build (no stars, no Saved tab) for a before and
/// after; `SavedSmokeTests` checks the behaviour. Stub only: it starts from
/// nothing saved.
final class SavedShotsTests: XCTestCase {
    private var app: XCUIApplication!
    private let timeout: TimeInterval = 10

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchEnvironment["TURAS_UITEST_STUB"] = "1"
    }

    func testSavedShotsLight() { shoot("light") }

    func testSavedShotsDark() {
        app.launchEnvironment["TURAS_UITEST_APPEARANCE"] = "dark"
        shoot("dark")
    }

    func testSavedShotsLargestText() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        shoot("ax")
    }

    private func shoot(_ variant: String) {
        app.launch()
        grantLocationIfAsked()
        _ = matching(prefix: "timeline.row.").firstMatch.waitForExistence(timeout: timeout)
        sleep(1)
        snapshot("timeline-\(variant)")

        let savedTab = app.buttons["home.tab.saved"]
        if savedTab.waitForExistence(timeout: 2) {
            savedTab.tap()
            sleep(1)
            snapshot("saved-empty-\(variant)")
            app.buttons["home.tab.bus"].tap()
            _ = matching(prefix: "timeline.row.").firstMatch.waitForExistence(timeout: timeout)
        }

        // College Green's stop view, starred.
        search("College Green")
        let stop = matching(prefix: "search.stop.").firstMatch
        if stop.waitForExistence(timeout: timeout) {
            stop.tap()
            _ = matching(prefix: "stop.row.").firstMatch.waitForExistence(timeout: timeout)
            sleep(1)
            snapshot("stop-\(variant)")
            tapIfThere("stop.save")
            snapshot("stop-saved-\(variant)")

            // The 39A from it, starred.
            let row = element("stop.row.1|39A|0|Ongar")
            if row.waitForExistence(timeout: timeout) {
                row.tap()
                _ = matching(prefix: "focus.arrival.").firstMatch.waitForExistence(timeout: timeout)
                sleep(2) // the camera frames the line
                snapshot("focus-\(variant)")
                tapIfThere("focus.save")
                snapshot("focus-saved-\(variant)")
                tapIfThere("focus.back")
            }
            tapIfThere("stop.back")
        }

        // A Luas stop too.
        app.buttons["home.tab.luas"].tap()
        let station = element("map.pin.LUAS-ABB")
        if station.waitForExistence(timeout: timeout) {
            sleep(2) // the map zooms out to the Luas circle
            station.tap()
            _ = matching(prefix: "stop.row.").firstMatch.waitForExistence(timeout: timeout)
            tapIfThere("stop.save")
            tapIfThere("stop.back")
        }

        if savedTab.exists {
            savedTab.tap()
            _ = matching(prefix: "saved.route.").firstMatch.waitForExistence(timeout: timeout)
            sleep(2) // every saved item answers
            snapshot("saved-list-\(variant)")
            if tapIfThere("saved.edit") {
                sleep(1)
                snapshot("saved-edit-\(variant)")
                tapIfThere("saved.edit")
            }
        }

        app.buttons["home.tab.bus"].tap()
        _ = matching(prefix: "timeline.row.").firstMatch.waitForExistence(timeout: timeout)
        sleep(2)
        snapshot("timeline-starred-\(variant)")
    }

    // MARK: - Helpers

    @discardableResult
    private func tapIfThere(_ id: String) -> Bool {
        let target = element(id)
        guard target.waitForExistence(timeout: 2) else { return false }
        target.tap()
        sleep(1)
        return true
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func grantLocationIfAsked() {
        let allow = app.buttons["home.priming.allow"]
        guard allow.waitForExistence(timeout: 3) else { return }
        allow.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allowWhileUsing = springboard.buttons["Allow While Using App"]
        if allowWhileUsing.waitForExistence(timeout: 20) {
            allowWhileUsing.tap()
        }
        sleep(1)
    }

    private func matching(prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func search(_ text: String) {
        let field = app.textFields["home.search.field"]
        _ = field.waitForExistence(timeout: timeout)
        field.tap()
        let clear = app.buttons["Clear search text"]
        if clear.exists {
            clear.tap()
        }
        field.typeText(text)
        _ = matching(prefix: "search.").firstMatch.waitForExistence(timeout: timeout)
        sleep(1)
    }
}
