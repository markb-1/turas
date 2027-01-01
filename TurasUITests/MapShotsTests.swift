import XCTest

/// Screenshots of the map for review, against the real server and MapKit
/// (live only: TEST_RUNNER_TURAS_UITEST_LIVE=1). The bus and train
/// timeline, zoomed out and in, a stop, and route screens: 39A both ways,
/// a train row, the DART, both Luas lines and a long rail route. For dark
/// mode, run it again after `xcrun simctl ui <id> appearance dark`.
/// Nothing is asserted beyond reaching each screen: the pictures are the
/// point.
final class MapShotsTests: XCTestCase {
    private var app: XCUIApplication!
    private let live = ProcessInfo.processInfo.environment["TURAS_UITEST_LIVE"] == "1"
    private let timeout: TimeInterval = 30
    /// Time for the vehicles, the camera and the map tiles to land.
    private let settle: UInt32 = 5

    override func setUpWithError() throws {
        try XCTSkipIf(!live, "screenshots of live data")
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private func shot(_ name: String) {
        sleep(settle)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func firstMatch(prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    private func waitForRow() {
        XCTAssertTrue(firstMatch(prefix: "timeline.row.").waitForExistence(timeout: timeout), "a timeline row")
    }

    private func search(_ text: String) {
        let field = app.textFields["home.search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: timeout))
        field.tap()
        if app.buttons["Clear search text"].exists {
            app.buttons["Clear search text"].tap()
        }
        field.typeText(text)
    }

    /// Searches, opens the route result with `id` (agency|name) and shoots it,
    /// then both ways when `flip`.
    private func route(_ query: String, id: String, name: String, tab: String = "bus", flip: Bool = false) {
        // Search ranks the tab's mode first.
        app.buttons["home.tab.\(tab)"].tap()
        waitForRow()
        search(query)
        let result = element("search.route.\(id)")
        guard result.waitForExistence(timeout: timeout) else {
            XCTFail("no route result \(id)")
            app.buttons["Cancel"].firstMatch.tap()
            return
        }
        result.tap()
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        shot(name)
        if flip, app.buttons["focus.flip"].exists {
            app.buttons["focus.flip"].tap()
            shot("\(name)-flipped")
        }
    }

    private func back() {
        app.buttons["focus.back"].tap()
        waitForRow()
    }

    private var map: XCUIElement { element("home.map") }

    func testMapShots() {
        app.launch()
        if app.buttons["home.priming.allow"].waitForExistence(timeout: 3) {
            app.buttons["home.priming.allow"].tap()
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow While Using App"]
            if allow.waitForExistence(timeout: 90) { allow.tap() }
        }
        waitForRow()
        shot("timeline-bus")
        map.pinch(withScale: 0.35, velocity: -1)
        shot("timeline-bus-zoomed-out")
        app.buttons["home.nearMe"].tap()
        sleep(2)
        map.pinch(withScale: 3, velocity: 2)
        shot("timeline-bus-zoomed-in")
        app.buttons["home.nearMe"].tap()

        app.buttons["home.tab.train"].tap()
        waitForRow()
        shot("timeline-train")
        firstMatch(prefix: "timeline.row.").tap()
        XCTAssertTrue(element("focus.panel").waitForExistence(timeout: timeout))
        shot("route-train-row")
        back()
        app.buttons["home.tab.bus"].tap()
        waitForRow()

        search("College Green")
        let stop = firstMatch(prefix: "search.stop.")
        XCTAssertTrue(stop.waitForExistence(timeout: timeout))
        stop.tap()
        XCTAssertTrue(element("stop.panel").waitForExistence(timeout: timeout))
        shot("stop-view")
        app.buttons["stop.back"].tap()
        waitForRow()

        route("39A", id: "1|39A", name: "route-39A", flip: true)
        map.pinch(withScale: 3, velocity: 2)
        shot("route-39A-zoomed-in")
        back()
        route("DART", id: "IR|DART", name: "route-dart", tab: "train", flip: true)
        back()
        route("Green", id: "10000|Green", name: "route-luas-green", tab: "luas")
        back()
        route("Red", id: "10000|Red", name: "route-luas-red", tab: "luas")
        back()
        route("rail", id: "IR|rail", name: "route-rail", tab: "train")
        map.pinch(withScale: 0.2, velocity: -2)
        shot("route-rail-zoomed-out")
        back()
    }
}
