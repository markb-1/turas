import XCTest

/// Walks the home screen: timeline → Luas and Train tabs → stop search
/// (opens the stop view) → route search → route focus → flip → back → a
/// row's focus → place search; and the stop view: a pin → stop view →
/// row → route focus → back → back, then a Luas station pin. A
/// screenshot is attached at each step. Runs against the in-app stub by
/// default; with TEST_RUNNER_TURAS_UITEST_LIVE=1 it uses the real server.
///
/// Before running: set the simulator's location (College Green) and, to
/// exercise the priming card, reset the app's location permission:
///   xcrun simctl location <id> set 53.3441,-6.2595
///   xcrun simctl privacy <id> reset location com.turas.Turas
final class HomeSmokeTests: XCTestCase {
    private var app: XCUIApplication!
    private let live = ProcessInfo.processInfo.environment["TURAS_UITEST_LIVE"] == "1"
    /// Under the app's 30 s refresh, or a screen that missed its first fetch passes.
    private let timeout: TimeInterval = 20

    /// The stop view's message when nothing is leaving (`StopModel.emptyMessage`).
    private static let stopEmptyMessage = "Nothing leaving in the next 90 minutes"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        if !live {
            app.launchEnvironment["TURAS_UITEST_STUB"] = "1"
        }
    }

    // MARK: - Helpers

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Whether the bottom half's background is dark: the average of the
    /// screenshot's left edge, which is all gutter, at three quarters down.
    private func screenIsDark() -> Bool {
        guard let image = app.screenshot().image.cgImage,
              let strip = image.cropping(to: CGRect(x: 4, y: image.height * 3 / 4, width: 8, height: 8)) else { return false }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2]) < 3 * 128
    }

    /// Either the priming card (first launch) or nothing (already decided).
    private func grantLocationIfAsked() {
        let allow = app.buttons["home.priming.allow"]
        guard allow.waitForExistence(timeout: 3) else { return }
        allow.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allowWhileUsing = springboard.buttons["Allow While Using App"]
        // A slow machine has taken 46 s to show it.
        XCTAssertTrue(allowWhileUsing.waitForExistence(timeout: 90), "iOS asks for the location")
        allowWhileUsing.tap()
        // The first screenshot must not catch the card on its way out.
        XCTAssertTrue(waitForDisappearance(element("home.priming")), "the priming card goes once location is decided")
    }

    /// Elements whose identifier starts with `prefix`.
    private func matching(prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    /// Timeline rows (hidden from accessibility while another panel covers them).
    private var rows: XCUIElementQuery { matching(prefix: "timeline.row.") }

    /// Stop view rows.
    private var stopRows: XCUIElementQuery { matching(prefix: "stop.row.") }

    private func firstRow(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: timeout), "a timeline row appears", file: file, line: line)
        return rows.firstMatch
    }

    private func firstMatch(prefix: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let element = matching(prefix: prefix).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(prefix) result appears", file: file, line: line)
        return element
    }

    /// A stop pin to tap. Against the stub, the pin of `stubId` (the stub's
    /// stops are known and placed on screen); live, the first pin that can
    /// be tapped (on screen, not under the search field).
    private func pin(stubId: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        if !live {
            let pin = element("map.pin.\(stubId)")
            XCTAssertTrue(pin.waitForExistence(timeout: timeout), "the pin for \(stubId) appears", file: file, line: line)
            // The Luas and Train tabs zoom the map out: wait for it to settle.
            let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: pin)
            XCTAssertEqual(XCTWaiter().wait(for: [hittable], timeout: timeout), .completed,
                           "the pin for \(stubId) is tappable", file: file, line: line)
            return pin
        }
        let pins = matching(prefix: "map.pin.")
        XCTAssertTrue(pins.firstMatch.waitForExistence(timeout: timeout), "a stop pin appears", file: file, line: line)
        let pin = pins.allElementsBoundByIndex.first { $0.isHittable } ?? pins.firstMatch
        XCTAssertTrue(pin.isHittable, "a pin is tappable", file: file, line: line)
        return pin
    }

    /// Waits for the stop view's answer and says whether it has rows. The
    /// stub's stops always do; live, a stop with nothing leaving shows the
    /// empty message instead, which also counts.
    private func waitForStopAnswer(_ failure: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard live else {
            XCTAssertTrue(stopRows.firstMatch.waitForExistence(timeout: timeout), failure, file: file, line: line)
            return true
        }
        let rows = stopRows.firstMatch
        let empty = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", Self.stopEmptyMessage)).firstMatch
        let answered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in rows.exists || empty.exists }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [answered], timeout: timeout), .completed,
                       "\(failure), or says nothing is leaving", file: file, line: line)
        return rows.exists
    }

    /// Waits for an element to go (`waitForNonExistence` needs Xcode 16).
    private func waitForDisappearance(_ element: XCUIElement) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    /// Any element by identifier (SwiftUI containers appear as "other" elements).
    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func search(_ text: String) {
        let field = app.textFields["home.search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: timeout))
        field.tap()
        let clear = app.buttons["Clear search text"]
        if clear.exists {
            clear.tap()
        }
        field.typeText(text)
    }


    /// Flicks the results up from the centre of a row clearly above the
    /// keyboard (the list's own frame runs under the keyboard, whose
    /// reported frame leaves out its suggestion bar: a swipe there would
    /// type). A flick, not a press and drag: held, a row takes the touch.
    private func scrollResults() {
        let keyboard = app.keyboards.firstMatch
        let limit = keyboard.exists ? keyboard.frame.minY - 60 : app.frame.maxY
        let list = app.descendants(matching: .any).matching(identifier: "search.results").firstMatch
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.'")).allElementsBoundByIndex
        let row = rows.first { $0.frame.minY >= list.frame.minY && $0.frame.midY < limit }
        (row ?? list).swipeUp(velocity: .default)
    }

    // MARK: - Tests

    func testTimelineSearchFocusAndBack() {
        app.launch()
        grantLocationIfAsked()

        _ = firstRow()
        snapshot("timeline-bus")

        app.buttons["home.tab.luas"].tap()
        _ = firstRow()
        snapshot("timeline-luas")
        app.buttons["home.tab.train"].tap()
        _ = firstRow()
        snapshot("timeline-train")
        app.buttons["home.tab.bus"].tap()
        _ = firstRow()

        // Stop search: opens the stop view at that stop; back is the timeline.
        // "College Green", not "College": live, the server ranks by name
        // only and "College" puts College Manor, Dundalk first.
        search("College Green")
        let stop = firstMatch(prefix: "search.stop.")
        snapshot("search-stop")
        stop.tap()
        XCTAssertTrue(element("stop.panel").waitForExistence(timeout: timeout))
        XCTAssertFalse(rows.firstMatch.exists, "the covered timeline is hidden from accessibility")
        snapshot("stop-from-search")
        app.buttons["stop.back"].tap()
        _ = firstRow()
        XCTAssertFalse(element("stop.panel").exists)
        snapshot("after-stop")

        // Route search: opens focus.
        search("39A")
        let route = firstMatch(prefix: "search.route.")
        snapshot("search-route")
        route.tap()
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        XCTAssertTrue(firstMatch(prefix: "focus.arrival.").exists)
        XCTAssertFalse(rows.firstMatch.exists, "the covered timeline is hidden from accessibility")
        snapshot("focus")
        app.buttons["focus.flip"].tap()
        XCTAssertTrue(firstMatch(prefix: "focus.arrival.").exists)
        snapshot("focus-flipped")
        app.buttons["focus.back"].tap()
        _ = firstRow()
        XCTAssertFalse(element("focus.panel").exists)
        snapshot("after-back")

        // A row opens focus too.
        firstRow().tap()
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        app.buttons["focus.back"].tap()
        _ = firstRow()

        // Place search: flies the map. Live, Phoenix Park has nothing
        // leaving within 300 m, so no rows are expected after it.
        search("Phoenix")
        let place = firstMatch(prefix: "search.place.")
        snapshot("search-place")
        place.tap()
        XCTAssertTrue(app.textFields["home.search.field"].waitForExistence(timeout: timeout))
        XCTAssertTrue(waitForDisappearance(element("search.results")), "back to the timeline panel")
        snapshot("after-place")
    }

    func testStopViewFromPinRowFocusAndBack() {
        app.launch()
        grantLocationIfAsked()
        _ = firstRow()

        // A pin opens the stop view; the timeline is covered. Against the
        // stub, Dame Street: College Green sits under the marker and the
        // user's dot, and Trinity has nothing leaving.
        pin(stubId: "8220DB000401").tap()
        XCTAssertTrue(element("stop.panel").waitForExistence(timeout: timeout))
        XCTAssertTrue(element("stop.name").exists)
        if !live {
            XCTAssertEqual(element("stop.name").label, "Dame Street", "the header names the tapped stop")
            XCTAssertTrue(element("map.pin.8220DB000401").isSelected, "VoiceOver hears the open stop's pin as selected")
            XCTAssertFalse(element("map.pin.8220DB000400").isSelected, "and no other pin")
        }
        XCTAssertFalse(rows.firstMatch.exists, "the covered timeline is hidden from accessibility")
        let hasRows = waitForStopAnswer("the stop view lists departures")
        snapshot("stop-view")

        // A row opens route focus; back returns to the stop view, not the timeline.
        if hasRows {
            stopRows.firstMatch.tap()
            XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
            XCTAssertFalse(stopRows.firstMatch.exists, "the covered stop view is hidden too")
            snapshot("stop-focus")
            XCTAssertEqual(app.buttons["focus.back"].label, "Back to stop")
            app.buttons["focus.back"].tap()
            XCTAssertTrue(element("stop.panel").waitForExistence(timeout: timeout))
            XCTAssertFalse(element("focus.panel").exists)
            XCTAssertTrue(stopRows.firstMatch.waitForExistence(timeout: timeout))
            snapshot("stop-after-focus")
        }

        // Back again: the timeline.
        app.buttons["stop.back"].tap()
        _ = firstRow()
        XCTAssertFalse(element("stop.panel").exists)
        snapshot("after-stop-back")

        // Luas: station pins, and a station opens its stop view. Against
        // the stub, Abbey Street lists both directions.
        app.buttons["home.tab.luas"].tap()
        _ = firstRow()
        let station = pin(stubId: "LUAS-ABB")
        snapshot("timeline-luas-stations")
        station.tap()
        XCTAssertTrue(element("stop.panel").waitForExistence(timeout: timeout))
        if !live {
            XCTAssertEqual(element("stop.name").label, "Abbey Street", "the header names the tapped station")
        }
        _ = waitForStopAnswer("a Luas stop lists both directions")
        if !live {
            XCTAssertEqual(stopRows.count, 2, "Abbey Street lists both directions")
        }
        snapshot("stop-luas")
        app.buttons["stop.back"].tap()
        _ = firstRow()
    }

    /// Every time style on screen in light and dark: the bus timeline and the
    /// College Green stop view (live late, realtime on time and late,
    /// timetable, cancelled first and later times), then 39A's route focus.
    /// Stub only: the live server has no guaranteed late or realtime rows.
    func testTimeStylesInLightAndDark() throws {
        try XCTSkipIf(live, "needs the stub's late and realtime rows")
        // The app sets the appearance itself: simulators can ignore
        // XCUIDevice's. The pixels are still checked, or the pictures would
        // prove nothing.
        func styleSnapshot(_ screen: String, _ appearance: String) {
            XCTAssertEqual(screenIsDark(), appearance == "dark", "\(screen) is not \(appearance)")
            snapshot("styles-\(screen)-\(appearance)")
        }

        for appearance in ["light", "dark"] {
            app.launchEnvironment["TURAS_UITEST_APPEARANCE"] = appearance
            app.launch()
            grantLocationIfAsked()

            _ = firstRow()
            let late = element("timeline.row.1|39A|0|Ongar")
            // Minutes count down while the test runs, so only the source and the delay are checked.
            XCTAssertTrue(late.label.contains("Live, ") && late.label.contains(", 3 minutes late"), late.label)
            let estimated = element("timeline.row.1|15|0|Clongriffin")
            XCTAssertTrue(estimated.label.contains("Estimated, ") && !estimated.label.contains("late"), estimated.label)
            styleSnapshot("timeline", appearance)

            search("College Green")
            firstMatch(prefix: "search.stop.").tap()
            XCTAssertTrue(stopRows.firstMatch.waitForExistence(timeout: timeout))
            let stopLate = element("stop.row.1|15|0|Clongriffin")
            XCTAssertTrue(stopLate.label.contains("Estimated, ") && stopLate.label.contains(", 5 minutes late"), stopLate.label)
            styleSnapshot("stop", appearance)

            element("stop.row.1|39A|0|Ongar").tap()
            XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
            XCTAssertTrue(firstMatch(prefix: "focus.arrival.").exists)
            // The route screen says the same as the row that opened it.
            let live = element("focus.arrival.stub-2").label
            XCTAssertTrue(live.hasSuffix("live, 3 minutes late"), live)
            XCTAssertTrue(element("focus.arrival.stub-14").label.hasSuffix("estimated"))
            XCTAssertTrue(element("focus.arrival.stub-20").label.hasSuffix("scheduled"))
            styleSnapshot("focus", appearance)
            app.terminate()
        }
    }

    func testTimelineAtAccessibilityTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"]
        app.launch()
        grantLocationIfAsked()
        let row = firstRow()
        XCTAssertTrue(row.isHittable, "the row wraps rather than disappearing at the largest size")
        snapshot("timeline-ax")
        row.tap()
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        _ = element("focus.back").waitForExistence(timeout: timeout)
        snapshot("focus-ax")
        app.buttons["focus.back"].tap()
        search("College Green")
        firstMatch(prefix: "search.stop.").tap()
        XCTAssertTrue(element("stop.panel").waitForExistence(timeout: timeout))
        _ = waitForStopAnswer("the stop view lists departures")
        snapshot("stop-ax")
    }

    /// The location prompt keeps both buttons on screen and tappable, with
    /// no scrolling, from the default text size to the largest; where its
    /// words do not fit they scroll above the buttons. Asks iOS to
    /// forget the app's location answer first, so the prompt shows, and
    /// grants it after, as the other tests expect.
    func testLocationPromptButtonsAreReachableAtEveryTextSize() {
        let sizes = ["L", "AccessibilityM", "AccessibilityXXXL"]
        for size in sizes {
            app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"]
            app.resetAuthorizationStatus(for: .location)
            app.launch()
            let allow = app.buttons["home.priming.allow"]
            let notNow = app.buttons["home.priming.notNow"]
            XCTAssertTrue(allow.waitForExistence(timeout: timeout), "the prompt shows at \(size)")
            snapshot("priming-\(size)")
            let screen = app.windows.firstMatch.frame
            for button in [allow, notNow] {
                XCTAssertTrue(button.isHittable, "\(button.identifier) can be tapped at \(size)")
                XCTAssertTrue(screen.contains(button.frame), "\(button.identifier) at \(button.frame) is on the screen \(screen) at \(size)")
            }
            // Whole, or (when it scrolls) its last line can be brought into view.
            let text = element("home.priming.text")
            let words = element("home.priming.words")
            if words.exists {
                for _ in 0..<3 where text.frame.maxY > words.frame.maxY + 1 {
                    words.swipeUp()
                }
                XCTAssertLessThanOrEqual(text.frame.maxY, words.frame.maxY + 1, "the explanation scrolls into view at \(size)")
            } else {
                XCTAssertTrue(screen.contains(text.frame), "the explanation is on the screen at \(size)")
            }
            XCTAssertTrue(allow.isHittable && notNow.isHittable, "the buttons stay put while it scrolls")
            if size == sizes.last {
                snapshot("priming-\(size)-scrolled")
                grantLocationIfAsked()
            }
            app.terminate()
        }
    }

    /// A place: the routes that go there come first, two of them above the
    /// keyboard, the routes that only end there are gone, the same-named
    /// stops are one row; scrolling hides the keyboard; a route there opens
    /// its screen at its stop, listing only the trips that get there; the
    /// merged stop's view has every member's rows. A route number puts the
    /// route first. Stub only: the live answers change.
    func testPlaceSearchListsTheRoutesThatGoThere() throws {
        try XCTSkipIf(live, "needs the stub's routes to Dundrum")
        app.launch()
        grantLocationIfAsked()
        _ = firstRow()

        search("dundrum")
        let first = element("search.routeThere.10000|Green|0")
        XCTAssertTrue(first.waitForExistence(timeout: timeout))
        XCTAssertTrue(first.label.hasPrefix("Route Green to Brides Glen, from Trinity, "), first.label)
        let second = element("search.routeThere.1|14|0")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists)
        XCTAssertLessThan(second.frame.maxY, keyboard.frame.minY, "two results show above the keyboard")
        XCTAssertFalse(matching(prefix: "search.route.").firstMatch.exists, "no two-ended rows when the routes there say it")
        let merged = element("search.stop.8250DB006041")
        XCTAssertTrue(merged.label.contains("4 stops"), merged.label)
        snapshot("search-place")

        // A slow runner can take a flick as a tap's start: up to three.
        for _ in 0..<3 where keyboard.exists {
            scrollResults()
            _ = keyboard.waitForExistence(timeout: 0) // let the frame settle
            sleep(2)
        }
        XCTAssertTrue(waitForDisappearance(keyboard), "scrolling hides the keyboard")
        XCTAssertEqual(app.textFields["home.search.field"].value as? String, "dundrum", "the flick typed nothing")

        search("dundrum") // back to the top of the list
        XCTAssertTrue(first.waitForExistence(timeout: timeout))
        first.tap()
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        XCTAssertTrue(element("focus.arrival.stub-Green-3").waitForExistence(timeout: timeout))
        XCTAssertFalse(element("focus.arrival.stub-Green-2").exists, "the tram to St. Stephen's Green stops short of Dundrum")
        XCTAssertTrue(element("focus.arrival.stub-Green-8").exists, "Sandyford is past it")
        snapshot("focus-route-there")
        app.buttons["focus.back"].tap()
        _ = firstRow()

        search("malahide")
        element("search.routeThere.IR|DART|0").tap()
        XCTAssertTrue(element("focus.arrival.stub-DART-9").waitForExistence(timeout: timeout))
        XCTAssertFalse(element("focus.arrival.stub-DART-5").exists, "Howth trains do not go to Malahide")
        app.buttons["focus.back"].tap()

        search("dundrum")
        element("search.stop.8250DB006041").tap()
        XCTAssertTrue(stopRows.firstMatch.waitForExistence(timeout: timeout))
        XCTAssertEqual(stopRows.count, 4, "every member's rows on one board")
        XCTAssertTrue(element("stop.caption").label.hasPrefix("4 stops"), element("stop.caption").label)
        snapshot("stop-merged")

        search("39A")
        let route = firstMatch(prefix: "search.route.1|39A")
        XCTAssertTrue(element("search.header.routes").exists)
        XCTAssertFalse(element("search.header.routesThere").exists)
        XCTAssertTrue(route.isHittable)
    }

    /// A route that runs inbound only (118, 77X, 126B, ...) opens in the
    /// direction it runs, with no flip button. Live only: the stub has none.
    func testOneWayRouteFromSearch() throws {
        try XCTSkipIf(!live, "needs the server's one-way routes")
        app.launch()
        grantLocationIfAsked()
        _ = firstRow()
        search("118")
        firstMatch(prefix: "search.route.1|118").tap()
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        sleep(3)
        XCTAssertFalse(app.buttons["focus.flip"].exists)
        snapshot("focus-one-way")
    }
}
