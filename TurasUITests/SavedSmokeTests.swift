import XCTest

/// The Saved tab against the in-app stub: empty at first; stars in the stop
/// view and route focus save with Undo; the Saved list shows both with
/// their times, opens them and comes back; starred pins; a swipe deletes;
/// the last tab is remembered across launches. Stub only: every launch
/// starts from nothing saved (`TURAS_UITEST_KEEP_SAVED=1` keeps it).
final class SavedSmokeTests: XCTestCase {
    private var app: XCUIApplication!
    /// Under the app's 30 s refresh, or a screen that missed its first fetch passes.
    private let timeout: TimeInterval = 20

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(ProcessInfo.processInfo.environment["TURAS_UITEST_LIVE"] == "1", "needs the stub's stops and a fresh Saved list")
        app = XCUIApplication()
        app.launchEnvironment["TURAS_UITEST_STUB"] = "1"
        app.launchEnvironment["TURAS_UITEST_HOLD_NOTE"] = "1"
    }

    func testStarsFillTheSavedTab() {
        launch()

        // Empty at first.
        tap("home.tab.saved")
        XCTAssertTrue(element("saved.empty").waitForExistence(timeout: timeout))
        XCTAssertTrue(element("saved.empty").label.contains("Star a stop or route to keep it here."))
        XCTAssertFalse(element("map.pin.8220DB000400").exists, "no saved stops, no pins")
        tap("home.tab.bus")
        XCTAssertTrue(matching(prefix: "timeline.row.").firstMatch.waitForExistence(timeout: timeout))

        // The stop view's star, with Undo.
        search("College Green")
        matching(prefix: "search.stop.").firstMatch.tap()
        XCTAssertTrue(matching(prefix: "stop.row.").firstMatch.waitForExistence(timeout: timeout))
        let star = app.buttons["stop.save"]
        XCTAssertEqual(star.label, "Save stop")
        star.tap()
        XCTAssertTrue(element("save.note").waitForExistence(timeout: timeout))
        XCTAssertEqual(star.label, "Saved")
        tap("save.undo")
        XCTAssertEqual(star.label, "Save stop", "Undo takes it away again")
        star.tap()
        XCTAssertEqual(star.label, "Saved")

        // Route focus's star.
        tap("stop.row.1|39A|0|Ongar")
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        let routeStar = app.buttons["focus.save"]
        XCTAssertTrue(routeStar.waitForExistence(timeout: timeout))
        XCTAssertEqual(routeStar.label, "Save route")
        routeStar.tap()
        XCTAssertEqual(routeStar.label, "Saved")
        tap("focus.back")
        tap("stop.back")

        // The bus timeline's pin for it carries a star.
        let pin = element("map.pin.8220DB000400")
        XCTAssertTrue(pin.waitForExistence(timeout: timeout))
        XCTAssertTrue(pin.label.hasSuffix(", saved"), pin.label)

        // The Saved list: the route with its times, then the stop.
        tap("home.tab.saved")
        XCTAssertTrue(app.buttons["home.tab.saved"].isSelected)
        let route = matching(prefix: "saved.route.").firstMatch
        XCTAssertTrue(route.waitForExistence(timeout: timeout))
        XCTAssertTrue(waitForLabel(route, containing: "39A to Ongar from College Green"), route.label)
        XCTAssertTrue(waitForLabel(route, containing: "Live, "), route.label)
        let stop = element("saved.stop.bus|8220DB000400")
        XCTAssertTrue(stop.waitForExistence(timeout: timeout))
        XCTAssertTrue(waitForLabel(stop, containing: "39A to Ongar, live"), stop.label)
        XCTAssertTrue(element("map.pin.8220DB000400").exists, "the saved stop is a pin on Saved")
        XCTAssertFalse(matching(prefix: "timeline.row.").firstMatch.exists, "no timeline under Saved")

        // A saved route opens focus; back is Saved.
        route.tap()
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        XCTAssertEqual(app.buttons["focus.back"].label, "Back to saved")
        XCTAssertEqual(app.buttons["focus.save"].label, "Saved")
        tap("focus.back")
        XCTAssertTrue(route.waitForExistence(timeout: timeout))

        // A saved stop opens its stop view; back is Saved.
        stop.tap()
        XCTAssertTrue(element("stop.panel").waitForExistence(timeout: timeout))
        XCTAssertEqual(app.buttons["stop.back"].label, "Back to saved")
        XCTAssertEqual(app.buttons["stop.save"].label, "Saved")
        tap("stop.back")
        XCTAssertTrue(stop.waitForExistence(timeout: timeout))

        // Swipe to delete, until the list is empty again.
        stop.swipeLeft()
        tapDelete()
        XCTAssertTrue(waitForDisappearance(stop))
        route.swipeLeft()
        tapDelete()
        XCTAssertTrue(element("saved.empty").waitForExistence(timeout: timeout))
    }

    func testEditDeletesAndTheLastTabIsRemembered() {
        launch()
        // Save Dame Street from its pin.
        let pin = element("map.pin.8220DB000401")
        XCTAssertTrue(pin.waitForExistence(timeout: timeout))
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: pin)
        XCTAssertEqual(XCTWaiter().wait(for: [hittable], timeout: timeout), .completed)
        pin.tap()
        tap("stop.save")
        tap("stop.back")

        tap("home.tab.saved")
        XCTAssertTrue(element("saved.stop.bus|8220DB000401").waitForExistence(timeout: timeout))
        app.terminate()

        // Reopens on Saved, still saved.
        app.launchEnvironment["TURAS_UITEST_KEEP_SAVED"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["home.tab.saved"].waitForExistence(timeout: timeout))
        XCTAssertTrue(app.buttons["home.tab.saved"].isSelected, "the app reopens on the last tab")
        let stop = element("saved.stop.bus|8220DB000401")
        XCTAssertTrue(stop.waitForExistence(timeout: timeout))

        // Edit, then the row's delete control.
        tap("saved.edit")
        XCTAssertEqual(app.buttons["saved.edit"].label, "Done")
        // iOS folds the minus into the row ("Remove, Dame Street, …"): it sits at the leading edge.
        XCTAssertTrue(waitForLabel(stop, containing: "Remove"), stop.label)
        stop.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.5)).tap()
        tapDelete()
        XCTAssertTrue(element("saved.empty").waitForExistence(timeout: timeout))
        app.terminate()

        app.launch()
        XCTAssertTrue(element("saved.empty").waitForExistence(timeout: timeout), "the deletion was kept")
    }

    // MARK: - Helpers

    private func launch() {
        app.launch()
        let allow = app.buttons["home.priming.allow"]
        if allow.waitForExistence(timeout: 3) {
            allow.tap()
            let allowWhileUsing = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow While Using App"]
            // A slow machine has taken 46 s to show it.
            XCTAssertTrue(allowWhileUsing.waitForExistence(timeout: 90), "iOS asks for the location")
            allowWhileUsing.tap()
            XCTAssertTrue(waitForDisappearance(element("home.priming")))
        }
        XCTAssertTrue(matching(prefix: "timeline.row.").firstMatch.waitForExistence(timeout: timeout))
    }

    /// The swipe's or the edit control's Delete button.
    private func tapDelete() {
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: timeout))
        delete.tap()
    }

    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = element(id)
        XCTAssertTrue(target.waitForExistence(timeout: timeout), "\(id) appears", file: file, line: line)
        target.tap()
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String) -> Bool {
        let found = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        return XCTWaiter().wait(for: [found], timeout: timeout) == .completed
    }

    private func waitForDisappearance(_ element: XCUIElement) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    private func matching(prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func search(_ text: String) {
        let field = app.textFields["home.search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: timeout))
        field.tap()
        field.typeText(text)
        XCTAssertTrue(matching(prefix: "search.stop.").firstMatch.waitForExistence(timeout: timeout))
    }
}
