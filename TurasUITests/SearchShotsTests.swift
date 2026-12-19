import XCTest

/// Screenshots of searches for review (attachments): "dundrum" (a place:
/// routes that go there, merged stops, places), the same list scrolled (the
/// keyboard goes), "39A" (a route number), "malahide", a merged stop's view
/// and a route there's screen. In light, dark and at the largest text size.
/// No assertions beyond the waits, so the same file shoots an older build
/// for a before and after; `HomeSmokeTests` checks the behaviour. Stub by
/// default; TEST_RUNNER_TURAS_UITEST_LIVE=1 against the real server.
final class SearchShotsTests: XCTestCase {
    private var app: XCUIApplication!
    private let live = ProcessInfo.processInfo.environment["TURAS_UITEST_LIVE"] == "1"
    private var timeout: TimeInterval { live ? 30 : 10 }

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        if !live {
            app.launchEnvironment["TURAS_UITEST_STUB"] = "1"
        }
    }

    func testSearchShotsLight() { shoot("light") }

    func testSearchShotsDark() throws {
        try XCTSkipIf(live, "the app sets its own appearance only in stub runs")
        app.launchEnvironment["TURAS_UITEST_APPEARANCE"] = "dark"
        shoot("dark")
    }

    func testSearchShotsLargestText() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        shoot("ax")
    }

    private func shoot(_ variant: String) {
        app.launch()
        grantLocationIfAsked()
        _ = matching(prefix: "timeline.row.").firstMatch.waitForExistence(timeout: timeout)
        sleep(1) // the map settles and the timeline's place is the search's

        search("dundrum")
        snapshot("search-dundrum-\(variant)")
        scrollResults()
        sleep(1)
        snapshot("search-dundrum-scrolled-\(variant)")

        search("39A")
        snapshot("search-39A-\(variant)")

        search("malahide")
        snapshot("search-malahide-\(variant)")

        search("dundrum")
        // The bus "Dundrum Luas" stops: one row of four now, the first of
        // four rows before.
        let stop = element("search.stop.8250DB006041")
        for _ in 0..<6 where !stop.exists {
            scrollResults() // the list is lazy: rows below are not there yet
        }
        if stop.waitForExistence(timeout: timeout) {
            stop.tap()
            _ = matching(prefix: "stop.row.").firstMatch.waitForExistence(timeout: timeout)
            sleep(1)
            snapshot("stop-dundrum-\(variant)")
        }

        search("dundrum")
        let routeThere = matching(prefix: "search.routeThere.").firstMatch
        if routeThere.waitForExistence(timeout: 3) {
            routeThere.tap()
            _ = matching(prefix: "focus.arrival.").firstMatch.waitForExistence(timeout: timeout)
            sleep(2) // the camera frames the line
            snapshot("focus-route-there-\(variant)")
        }
    }

    // MARK: - Helpers

    /// Drags the results up from the lowest result row that is clearly above
    /// the keyboard (the list's own frame runs under it, and the keyboard's
    /// reported frame leaves out its suggestion bar: a drag there would type).
    private func scrollResults() {
        let keyboard = app.keyboards.firstMatch
        let limit = keyboard.exists ? keyboard.frame.minY - 70 : app.frame.maxY - 80
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.'")).allElementsBoundByIndex
        let visible = rows.map(\.frame).filter { $0.midY < limit && $0.minY > app.frame.height / 3 }
        let y = visible.map(\.midY).max() ?? app.frame.height * 0.45
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: y))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -100)))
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
        if allowWhileUsing.waitForExistence(timeout: 5) {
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

    /// Types `text` into the search field (opening it from any screen) and
    /// waits for the answer.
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
        sleep(live ? 3 : 1) // past the debounce, and MapKit's places
    }
}
