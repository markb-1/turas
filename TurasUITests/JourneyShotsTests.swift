import XCTest

/// Screenshots of journeys for review (attachments), in light, dark and at
/// the largest text size: route focus with Then…, each step of the builder,
/// the Saved tab with the stub's journey (`TURAS_UITEST_JOURNEYS=1`: a way
/// that makes its change, one that is tight) and the new one, the journey
/// view, and a leg's route focus over it. No assertions beyond the waits,
/// so the same file shoots an older build (no journeys, no Then…) for a
/// before and after; `JourneySmokeTests` checks the behaviour. Stub only.
final class JourneyShotsTests: XCTestCase {
    private var app: XCUIApplication!
    private let timeout: TimeInterval = 10

    override func setUpWithError() throws {
        continueAfterFailure = true
        try XCTSkipIf(ProcessInfo.processInfo.environment["TURAS_UITEST_LIVE"] == "1", "stub only")
        app = XCUIApplication()
        app.launchEnvironment["TURAS_UITEST_STUB"] = "1"
        app.launchEnvironment["TURAS_UITEST_JOURNEYS"] = "1"
    }

    func testJourneyShotsLight() { shoot("light") }

    func testJourneyShotsDark() {
        app.launchEnvironment["TURAS_UITEST_APPEARANCE"] = "dark"
        shoot("dark")
    }

    func testJourneyShotsLargestText() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        shoot("ax")
    }

    private func shoot(_ variant: String) {
        app.launch()
        grantLocationIfAsked()
        _ = matching(prefix: "timeline.row.").firstMatch.waitForExistence(timeout: timeout)

        // Route focus on the 39A, starred (both builds then have a Saved
        // list), with Then….
        let row = element("timeline.row.1|39A|0|Ongar")
        if row.waitForExistence(timeout: timeout) {
            row.tap()
            _ = matching(prefix: "focus.arrival.").firstMatch.waitForExistence(timeout: timeout)
            tapIfThere("focus.save")
            sleep(4) // the note goes, the camera frames the line
            snapshot("focus-\(variant)")
            if tapIfThere("focus.then") {
                snapshot("builder-getoff-\(variant)")
                if tapIfThere("builder.stop.8220DB000401") {
                    snapshot("builder-then-\(variant)")
                    if tapIfThere("builder.route.bus|1|15|0|Clongriffin|8220DB000400"), tapIfThere("builder.stop.8220DB001740") {
                        snapshot("builder-save-\(variant)")
                        tapIfThere("builder.save")
                    }
                }
            }
            tapIfThere("focus.back")
        }

        let savedTab = app.buttons["home.tab.saved"]
        guard savedTab.waitForExistence(timeout: 2) else { return }
        savedTab.tap()
        _ = matching(prefix: "saved.").firstMatch.waitForExistence(timeout: timeout)
        sleep(2) // every saved item answers
        snapshot("saved-\(variant)")

        let card = element("saved.journey.stub-journey")
        guard card.waitForExistence(timeout: 2) else { return }
        card.tap()
        _ = matching(prefix: "journey.connection.").firstMatch.waitForExistence(timeout: timeout)
        sleep(3) // the map frames the legs
        snapshot("journey-\(variant)")
        // In the list: `app.swipeUp()` starts at the screen's centre, on the map.
        let panel = app.windows.firstMatch
        panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
            .press(forDuration: 0.05, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        sleep(1)
        snapshot("journey-scrolled-\(variant)")

        let connection = matching(prefix: "journey.connection.A|").firstMatch
        if connection.waitForExistence(timeout: 2) {
            connection.tap()
            _ = matching(prefix: "focus.arrival.").firstMatch.waitForExistence(timeout: timeout)
            sleep(3)
            snapshot("journey-leg-\(variant)")
            tapIfThere("focus.back")
        }
        if tapIfThere("journey.edit") {
            snapshot("journey-edit-\(variant)")
            tapIfThere("journey.edit.done")
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func tapIfThere(_ id: String) -> Bool {
        let target = element(id)
        guard target.waitForExistence(timeout: 3) else { return false }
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
        if allowWhileUsing.waitForExistence(timeout: 90) {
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
}
