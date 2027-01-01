import XCTest

/// Journeys against the in-app stub: Then… in route focus builds one (the
/// 39A to Dame Street, then the 15 from College Green to Clongriffin) into
/// the Saved tab; the stub's own journey (`TURAS_UITEST_JOURNEYS=1`) shows
/// its ways, opens the journey view, a leg opens route focus and back
/// returns to the journey, then Saved. Stub only.
final class JourneySmokeTests: XCTestCase {
    private var app: XCUIApplication!
    /// Under the app's 30 s refresh, or a screen that missed its first fetch passes.
    private let timeout: TimeInterval = 20

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(ProcessInfo.processInfo.environment["TURAS_UITEST_LIVE"] == "1", "needs the stub's rides and a fresh Saved list")
        app = XCUIApplication()
        app.launchEnvironment["TURAS_UITEST_STUB"] = "1"
        app.launchEnvironment["TURAS_UITEST_HOLD_NOTE"] = "1"
    }

    func testThenBuildsAJourneyIntoTheSavedTab() {
        launch()
        tap("timeline.row.1|39A|0|Ongar")
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        tap("focus.then")

        // Where do you get off? Then take… what leaves near there.
        XCTAssertTrue(app.navigationBars["Where do you get off?"].waitForExistence(timeout: timeout))
        tap("builder.stop.8220DB000401") // Dame Street
        XCTAssertTrue(app.navigationBars["Then take…"].waitForExistence(timeout: timeout))
        XCTAssertFalse(element("builder.route.bus|1|39A|0|Ongar|8220DB000400").exists, "not the route just ridden")
        tap("builder.route.bus|1|15|0|Clongriffin|8220DB000400")
        XCTAssertTrue(app.navigationBars["Where do you get off?"].waitForExistence(timeout: timeout))
        tap("builder.stop.8220DB001740") // Clongriffin

        // Save, with Undo.
        let name = app.textFields["builder.name"]
        XCTAssertTrue(name.waitForExistence(timeout: timeout))
        XCTAssertEqual(name.value as? String, "To Clongriffin")
        tap("builder.save")
        XCTAssertTrue(waitForDisappearance(element("builder.sheet")))
        XCTAssertTrue(element("save.note").waitForExistence(timeout: timeout))

        tap("focus.back")
        tap("home.tab.saved")
        let card = matching(prefix: "saved.journey.").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: timeout))
        XCTAssertTrue(waitForLabel(card, containing: "To Clongriffin."), card.label)
        XCTAssertTrue(waitForLabel(card, containing: "39A bus at"), card.label)
        XCTAssertTrue(waitForLabel(card, containing: "15 bus at"), card.label)
    }

    func testTheJourneyViewListsConnectionsAndALegOpensRouteFocus() {
        app.launchEnvironment["TURAS_UITEST_JOURNEYS"] = "1"
        launch()
        tap("home.tab.saved")
        let card = element("saved.journey.stub-journey")
        XCTAssertTrue(card.waitForExistence(timeout: timeout))
        XCTAssertTrue(waitForLabel(card, containing: "Best way to St. Stephen's Green, via Dundrum Luas: leave in"), card.label)
        XCTAssertTrue(waitForLabel(card, containing: "Misses the"), card.label)
        XCTAssertTrue(waitForLabel(card, containing: "Via Balally Drive:"), card.label)
        XCTAssertTrue(waitForLabel(card, containing: "tight, 6 minutes to change"), card.label)

        card.tap()
        XCTAssertTrue(element("journey.panel").waitForExistence(timeout: timeout))
        let connections = matching(prefix: "journey.connection.")
        XCTAssertTrue(connections.firstMatch.waitForExistence(timeout: timeout))
        XCTAssertGreaterThanOrEqual(connections.count, 4, "3 via Dundrum and 1 via Balally")
        XCTAssertTrue(connections.firstMatch.label.hasPrefix("Best way to"), connections.firstMatch.label)
        XCTAssertTrue(element("journey.connection.A|stub-14c|stub-G51").label.contains("no bus reporting"))

        // A connection opens its first leg in route focus; back returns to
        // the journey, then Saved.
        tap("journey.connection.A|stub-14a|stub-G19")
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        XCTAssertEqual(app.buttons["focus.back"].label, "Back to journey")
        tap("focus.back")
        XCTAssertTrue(element("journey.panel").waitForExistence(timeout: timeout))
        tap("journey.back")
        XCTAssertTrue(card.waitForExistence(timeout: timeout))
    }

    /// The card is a button and so is each leg on it: a tap on the second
    /// leg's chip opens that leg, not the first.
    func testTappingTheSecondLegOpensThatLeg() {
        app.launchEnvironment["TURAS_UITEST_JOURNEYS"] = "1"
        launch()
        openStubJourney()
        let connection = element("journey.connection.A|stub-14a|stub-G19")
        XCTAssertTrue(connection.waitForExistence(timeout: timeout))
        connection.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.55)).tap()
        let panel = element("focus.panel")
        XCTAssertTrue(panel.waitForExistence(timeout: timeout))
        let green = panel.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Green'")).firstMatch
        XCTAssertTrue(green.waitForExistence(timeout: timeout), panel.debugDescription)
        XCTAssertFalse(panel.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Dundrum Luas'")).firstMatch.exists,
                       "not the 14 to Dundrum Luas")
    }

    /// The 14 never answers: after two refreshes (30 s) the card says so, with
    /// its own Retry (a button on the card's button). It keeps failing, or a
    /// slow machine's tap comes after a refresh has taken Retry away;
    /// SavedModelTests checks that Retry brings the times.
    func testALegThatNeverLoadsOffersRetryOnTheCard() {
        app.launchEnvironment["TURAS_UITEST_JOURNEYS"] = "1"
        app.launchEnvironment["TURAS_UITEST_FAIL_RIDES"] = "99"
        launch()
        tap("home.tab.saved")
        let card = element("saved.journey.stub-journey")
        XCTAssertTrue(card.waitForExistence(timeout: timeout))
        let failed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Via Dundrum Luas: 14 bus, couldn't refresh"), object: card)
        XCTAssertEqual(XCTWaiter().wait(for: [failed], timeout: 75), .completed, card.label)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "card-failed-light"
        shot.lifetime = .keepAlways
        add(shot)
        // [14] Couldn't refresh  Retry, on the first way's second line.
        card.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 205, dy: 82)).tap()
        XCTAssertFalse(element("journey.panel").waitForExistence(timeout: 5), "Retry does not open the journey")
        XCTAssertTrue(card.label.contains("couldn't refresh"), card.label)
    }

    func testDeletingEveryWayGoesBackToSaved() {
        app.launchEnvironment["TURAS_UITEST_JOURNEYS"] = "1"
        launch()
        openStubJourney()
        tap("journey.edit")
        for _ in 0..<2 {
            let delete = app.buttons["Delete this way"].firstMatch
            XCTAssertTrue(delete.waitForExistence(timeout: timeout))
            delete.tap()
        }
        tap("journey.edit.done")
        XCTAssertTrue(element("saved.empty").waitForExistence(timeout: timeout), "the journey went, and its view with it")
        XCTAssertTrue(app.buttons["home.tab.bus"].isHittable)
    }

    func testTheJourneyListScrollsAtTheLargestTextSize() {
        app.launchEnvironment["TURAS_UITEST_JOURNEYS"] = "1"
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launch()
        openStubJourney()
        let first = element("journey.connection.A|stub-14a|stub-G19")
        XCTAssertTrue(first.waitForExistence(timeout: timeout))
        let before = first.frame.minY
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        XCTAssertTrue(element("journey.panel").exists, "the drag scrolls, it does not close the journey")
        XCTAssertTrue(!first.exists || first.frame.minY < before - 100, "\(before) -> \(first.frame)")
    }

    // MARK: - Helpers

    private func openStubJourney() {
        tap("home.tab.saved")
        tap("saved.journey.stub-journey")
        XCTAssertTrue(element("journey.panel").waitForExistence(timeout: timeout))
    }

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
}
