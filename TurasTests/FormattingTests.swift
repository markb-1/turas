import XCTest
@testable import Turas

final class FormattingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_791_630_000)

    func testUpdatedText() {
        XCTAssertEqual(ArrivalFormatting.updatedText(since: now, now: now.addingTimeInterval(2)), "Updated just now")
        XCTAssertEqual(ArrivalFormatting.updatedText(since: now, now: now.addingTimeInterval(12)), "Updated 12s ago")
        XCTAssertEqual(ArrivalFormatting.updatedText(since: now, now: now.addingTimeInterval(185)), "Updated 3 min ago")
        XCTAssertEqual(ArrivalFormatting.updatedText(since: now, now: now.addingTimeInterval(-10)), "Updated just now")
    }

    func testCompassDirection() {
        XCTAssertEqual(GeoUtils.compassDirection(forBearing: 0), "north")
        XCTAssertEqual(GeoUtils.compassDirection(forBearing: 22), "north")
        XCTAssertEqual(GeoUtils.compassDirection(forBearing: 23), "north-east")
        XCTAssertEqual(GeoUtils.compassDirection(forBearing: 90), "east")
        XCTAssertEqual(GeoUtils.compassDirection(forBearing: 180), "south")
        XCTAssertEqual(GeoUtils.compassDirection(forBearing: 270), "west")
        XCTAssertEqual(GeoUtils.compassDirection(forBearing: 350), "north")
        XCTAssertEqual(GeoUtils.compassDirection(forBearing: -90), "west")
        XCTAssertEqual(GeoUtils.compassDirection(forBearing: 720), "north")
    }

    func testVehicleLabel() {
        XCTAssertEqual(AccessibilityText.vehicle(mode: .bus, routeId: "39A", bearing: 2), "Bus 39A heading north")
        XCTAssertEqual(AccessibilityText.vehicle(mode: .luas, routeId: "Green", bearing: 135), "Luas Green heading south-east")
        XCTAssertEqual(AccessibilityText.vehicle(mode: .train, routeId: "DART", bearing: nil), "Train DART")
    }

    func testRouteAndStopLabels() {
        XCTAssertEqual(AccessibilityText.route(name: "39A"), "Route 39A")
        XCTAssertEqual(AccessibilityText.route(name: "rail", operatorName: "Irish Rail"), "Train, Irish Rail", "GTFS's name for an InterCity")
        XCTAssertEqual(AccessibilityText.vehicle(mode: .train, routeId: "rail", bearing: nil), "Train")
        XCTAssertEqual(RouteName.display("rail"), "Train")
        XCTAssertEqual(RouteName.display("DART"), "DART")
        XCTAssertEqual(AccessibilityText.route(name: "220", operatorName: "Bus Éireann"), "Route 220, Bus Éireann")
        XCTAssertEqual(AccessibilityText.stop(name: "Parnell Square"), "Stop, Parnell Square")
        XCTAssertEqual(AccessibilityText.stops(names: ["College Green", "Dame Street"]), "2 stops: College Green, Dame Street")
    }

    func testArrivalLabel() {
        func arrival(in seconds: TimeInterval, live: Bool = true, source: DepartureSource? = nil, cancelled: Bool = false, delay: Int = 0, headsign: String? = "Ongar") -> StopArrival {
            StopArrival(id: "t", routeId: "39A", headsign: headsign, delay: delay,
                        predictedArrival: now.addingTimeInterval(seconds), isLive: live, isCancelled: cancelled, reportedSource: source)
        }
        // With the server's source: the timeline's words.
        XCTAssertEqual(AccessibilityText.arrival(arrival(in: 600, source: .live), now: now), "To Ongar, in 10 minutes, live")
        XCTAssertEqual(AccessibilityText.arrival(arrival(in: 600, live: false, source: .realtime, delay: 180), now: now),
                       "To Ongar, in 10 minutes, estimated, 3 minutes late")
        XCTAssertEqual(AccessibilityText.arrival(arrival(in: 600, live: false, source: .timetable, delay: 180), now: now),
                       "To Ongar, in 10 minutes, scheduled", "a timetable time has no delay to report")
        // Without it (an older server): is_live decides.
        XCTAssertEqual(AccessibilityText.arrival(arrival(in: 5 * 60 + 10), now: now), "To Ongar, in 5 minutes, live")
        XCTAssertEqual(AccessibilityText.arrival(arrival(in: 70, live: false), now: now), "To Ongar, in 1 minute, scheduled")
        XCTAssertEqual(AccessibilityText.arrival(arrival(in: 20, delay: 180), now: now), "To Ongar, due now, live, 3 minutes late")
        XCTAssertEqual(AccessibilityText.arrival(arrival(in: 600, delay: 90), now: now), "To Ongar, in 10 minutes, live",
                       "under 2 minutes late is not mentioned, as in the timeline")
        XCTAssertEqual(AccessibilityText.arrival(arrival(in: 600, cancelled: true), now: now), "To Ongar, cancelled")
        XCTAssertEqual(AccessibilityText.arrival(arrival(in: 600, headsign: nil), now: now), "in 10 minutes, live")
    }

    // MARK: - Departures

    func testFirstTimeText() {
        XCTAssertEqual(DepartureFormatting.firstTimeText(at: now.addingTimeInterval(30), now: now), "Due")
        XCTAssertEqual(DepartureFormatting.firstTimeText(at: now.addingTimeInterval(-30), now: now), "Due")
        XCTAssertEqual(DepartureFormatting.firstTimeText(at: now.addingTimeInterval(90), now: now), "1 min")
        XCTAssertEqual(DepartureFormatting.firstTimeText(at: now.addingTimeInterval(14 * 60 + 20), now: now), "14 min")
    }

    func testLaterTimeText() {
        XCTAssertEqual(DepartureFormatting.laterTimeText(at: now.addingTimeInterval(20), now: now), "Due")
        XCTAssertEqual(DepartureFormatting.laterTimeText(at: now.addingTimeInterval(14 * 60), now: now), "14")
        XCTAssertEqual(DepartureFormatting.laterTimeText(at: now.addingTimeInterval(27 * 60 + 59), now: now), "27")
    }

    // MARK: - Upcoming

    private func time(_ seconds: TimeInterval, _ trip: String = "t") -> DepartureTime {
        DepartureTime(tripId: trip, at: now.addingTimeInterval(seconds), delay: 0, source: .live, cancelled: false)
    }

    private func row(_ headsign: String, _ times: [DepartureTime]) -> NearbyDeparture {
        NearbyDeparture(route: "39A", agencyId: "1", direction: 0, headsign: headsign, stopId: "S", distanceM: 90, times: times)
    }

    func testUpcomingKeepsTimesUpTo30SecondsPast() {
        XCTAssertTrue(Upcoming.isUpcoming(now.addingTimeInterval(-30), now: now))
        XCTAssertFalse(Upcoming.isUpcoming(now.addingTimeInterval(-31), now: now))
        XCTAssertTrue(Upcoming.isUpcoming(now.addingTimeInterval(600), now: now))
    }

    func testUpcomingDeparturesDropDepartedTimesAndEmptyRows() {
        let rows = [
            row("Ongar", [time(-90, "gone"), time(-20, "due"), time(600, "later")]),
            row("Gone", [time(-45), time(-31)]),
            row("Empty", []),
        ]
        let upcoming = Upcoming.departures(rows, now: now)
        XCTAssertEqual(upcoming.map(\.headsign), ["Ongar"], "rows with no times left are hidden")
        XCTAssertEqual(upcoming.first?.times.map(\.tripId), ["due", "later"])
        XCTAssertEqual(upcoming.first?.id, rows[0].id, "the row keeps its identity")
    }

    func testUpcomingDeparturesResortByTheNewFirstTime() {
        let rows = [
            row("A", [time(-60), time(12 * 60)]),
            row("B", [time(3 * 60)]),
            row("C", [time(3 * 60)]),
        ]
        XCTAssertEqual(Upcoming.departures(rows, now: now).map(\.headsign), ["B", "C", "A"], "stable for equal first times")
    }

    func testUpcomingArrivals() {
        func arrival(_ id: String, in seconds: TimeInterval) -> StopArrival {
            StopArrival(id: id, routeId: "39A", headsign: nil, delay: 0, predictedArrival: now.addingTimeInterval(seconds), isLive: true, isCancelled: false)
        }
        let arrivals = [arrival("gone", in: -31), arrival("due", in: -30), arrival("later", in: 300)]
        XCTAssertEqual(Upcoming.arrivals(arrivals, now: now).map(\.id), ["due", "later"])
    }

    func testCountdownsTickWellUnderAMinute() {
        // A shown time lags the clock by at most one tick.
        XCTAssertLessThanOrEqual(DepartureFormatting.tick, 10)
        XCTAssertGreaterThanOrEqual(DepartureFormatting.tick, 5)
    }

    func testLateMinutes() {
        func time(delay: Int, source: DepartureSource = .live, cancelled: Bool = false) -> DepartureTime {
            DepartureTime(tripId: "t", at: now, delay: delay, source: source, cancelled: cancelled)
        }
        XCTAssertNil(DepartureFormatting.lateMinutes(time(delay: 119)), "under 2 minutes is on time")
        XCTAssertEqual(DepartureFormatting.lateMinutes(time(delay: 120)), 2)
        XCTAssertEqual(DepartureFormatting.lateMinutes(time(delay: 239, source: .realtime)), 3, "whole minutes, rounded down")
        XCTAssertNil(DepartureFormatting.lateMinutes(time(delay: 600, source: .timetable)), "a timetable time has no delay to show")
        XCTAssertNil(DepartureFormatting.lateMinutes(time(delay: 600, cancelled: true)))
        XCTAssertNil(DepartureFormatting.lateMinutes(time(delay: -300)), "early is not late")
        XCTAssertEqual(DepartureFormatting.lateText(minutes: 3), "3 min late")
    }

    func testArrivalSourceAndLateness() {
        func arrival(live: Bool, source: DepartureSource?, delay: Int = 180, cancelled: Bool = false) -> StopArrival {
            StopArrival(id: "t", routeId: "39A", headsign: nil, delay: delay, predictedArrival: now,
                        isLive: live, isCancelled: cancelled, reportedSource: source)
        }
        XCTAssertEqual(arrival(live: false, source: .realtime).source, .realtime)
        XCTAssertEqual(arrival(live: true, source: .timetable).source, .timetable, "the server's word wins")
        XCTAssertEqual(arrival(live: true, source: nil).source, .live)
        XCTAssertEqual(arrival(live: false, source: nil).source, .timetable)

        XCTAssertEqual(DepartureFormatting.lateMinutes(arrival(live: false, source: .realtime)), 3)
        XCTAssertNil(DepartureFormatting.lateMinutes(arrival(live: false, source: .timetable)))
        XCTAssertEqual(DepartureFormatting.lateMinutes(arrival(live: false, source: nil)), 3, "an older server's delay is still worth saying")
        XCTAssertNil(DepartureFormatting.lateMinutes(arrival(live: true, source: .live, delay: 119)))
        XCTAssertNil(DepartureFormatting.lateMinutes(arrival(live: true, source: .live, cancelled: true)))
    }

    func testDepartureLabelWithoutARouteNameOrDestination() {
        func row(_ route: String, _ headsign: String?) -> NearbyDeparture {
            NearbyDeparture(route: route, agencyId: "1", direction: 0, headsign: headsign, stopId: "S", distanceM: 90,
                            times: [DepartureTime(tripId: "t", at: now.addingTimeInterval(130), delay: 0, source: .realtime, cancelled: true)])
        }
        XCTAssertEqual(AccessibilityText.departure(row("rail", "Westport"), stopName: nil, now: now), "Train to Westport. Cancelled, 2 minutes.")
        XCTAssertEqual(AccessibilityText.departure(row("46A", nil), stopName: "College Green", now: now),
                       "46A, destination unknown, from College Green, 90 metres. Cancelled, 2 minutes.")
    }

    func testSavedRowLabels() {
        func row(_ route: String, _ headsign: String?, minutes: Int, source: DepartureSource = .live, cancelled: Bool = false) -> NearbyDeparture {
            NearbyDeparture(route: route, agencyId: "1", direction: 0, headsign: headsign, stopId: "S", distanceM: 0,
                            times: [DepartureTime(tripId: "t", at: now.addingTimeInterval(TimeInterval(minutes * 60)), delay: 0, source: source, cancelled: cancelled)])
        }
        XCTAssertEqual(AccessibilityText.departure(row("39A", "Ongar", minutes: 2), stopName: "College Green", now: now, showsDistance: false),
                       "39A to Ongar from College Green. Live, 2 minutes.", "no location: no distance")
        XCTAssertEqual(
            AccessibilityText.savedStop(name: "College Green", caption: "Stop 400 · 120 m",
                                        departures: [row("39A", "Ongar", minutes: 2), row("46A", nil, minutes: 8, source: .timetable),
                                                     row("rail", "Westport", minutes: 1, cancelled: true)],
                                        status: nil, now: now),
            "College Green, Stop 400 · 120 m. 39A to Ongar, live, 2 minutes. 46A, scheduled, 8 minutes. Train to Westport, cancelled, 1 minute."
        )
        XCTAssertEqual(AccessibilityText.savedStop(name: "Abbey Street", caption: nil, departures: [], status: "Loading", now: now),
                       "Abbey Street. Loading.")
    }

    func testDistanceAndWalkText() {
        XCTAssertEqual(DepartureFormatting.distanceText(metres: 90), "90 m")
        XCTAssertEqual(DepartureFormatting.distanceText(metres: 999), "999 m")
        XCTAssertEqual(DepartureFormatting.distanceText(metres: 1000), "1.0 km")
        XCTAssertEqual(DepartureFormatting.distanceText(metres: 1250), "1.3 km")
        XCTAssertEqual(DepartureFormatting.walkText(minutes: 1), "1 min walk")
        XCTAssertEqual(DepartureFormatting.walkText(minutes: 4), "4 min walk")
    }

    func testDepartureLabel() {
        func time(_ minutes: Int, source: DepartureSource = .live, cancelled: Bool = false, delay: Int = 0) -> DepartureTime {
            DepartureTime(tripId: "t\(minutes)", at: now.addingTimeInterval(TimeInterval(minutes * 60)), delay: delay, source: source, cancelled: cancelled)
        }
        func row(_ times: [DepartureTime], distance: Int = 90) -> NearbyDeparture {
            NearbyDeparture(route: "39A", agencyId: "1", direction: 0, headsign: "Ongar", stopId: "S", distanceM: distance, times: times)
        }

        XCTAssertEqual(
            AccessibilityText.departure(row([time(2), time(14), time(27)]), stopName: "College Green", now: now),
            "39A to Ongar from College Green, 90 metres. Live, 2 minutes, then 14 and 27 minutes."
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([time(0, source: .timetable), time(1)]), stopName: "College Green", now: now),
            "39A to Ongar from College Green, 90 metres. Scheduled, due now, then 1 minute."
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([time(5, source: .realtime)], distance: 1250), stopName: "Heuston", now: now),
            "39A to Ongar from Heuston, 1.3 kilometres. Estimated, 5 minutes."
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([time(3, cancelled: true), time(10, cancelled: true), time(20)]), stopName: "College Green", now: now),
            "39A to Ongar from College Green, 90 metres. Cancelled, 3 minutes, then 10 cancelled and 20 minutes."
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([time(0), time(1, cancelled: true)]), stopName: "College Green", now: now),
            "39A to Ongar from College Green, 90 metres. Live, due now, then 1 cancelled minute."
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([time(2), time(0)]), stopName: "College Green", now: now),
            "39A to Ongar from College Green, 90 metres. Live, 2 minutes, then due now."
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([]), stopName: "College Green", now: now),
            "39A to Ongar from College Green, 90 metres. No times."
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([time(2, delay: 200), time(14, delay: 600)]), stopName: "College Green", now: now),
            "39A to Ongar from College Green, 90 metres. Live, 2 minutes, 3 minutes late, then 14 minutes.",
            "only the first time's delay is spoken"
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([time(0, source: .realtime, delay: 60)]), stopName: nil, now: now),
            "39A to Ongar. Estimated, due now.",
            "under 2 minutes late is not mentioned"
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([time(4, source: .realtime, delay: 120)]), stopName: nil, now: now),
            "39A to Ongar. Estimated, 4 minutes, 2 minutes late."
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([time(4, source: .timetable, delay: 300)]), stopName: nil, now: now),
            "39A to Ongar. Scheduled, 4 minutes."
        )
        let noHeadsign = NearbyDeparture(route: "Green", agencyId: "10000", direction: 1, headsign: nil, stopId: "L", distanceM: 40, times: [time(3)])
        XCTAssertEqual(
            AccessibilityText.departure(noHeadsign, stopName: "Abbey Street", now: now),
            "Green, destination unknown, from Abbey Street, 40 metres. Live, 3 minutes."
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([time(2), time(14), time(27)]), stopName: nil, now: now),
            "39A to Ongar. Live, 2 minutes, then 14 and 27 minutes.",
            "the stop view names the stop in its header, not on every row"
        )
        XCTAssertEqual(
            AccessibilityText.departure(row([]), stopName: nil, now: now),
            "39A to Ongar. No times."
        )
    }

    // MARK: - Server errors

    func testServerErrorMessages() {
        let cases: [(Int, String)] = [
            (401, "API key issue. Check configuration."),
            (403, "API key issue. Check configuration."),
            (429, "Too many requests. Retrying..."),
            (503, "Server is starting up. Retrying..."),
            (500, "Service temporarily unavailable. Retrying..."),
            (404, "Network error (404). Check your connection."),
        ]
        for (code, message) in cases {
            XCTAssertEqual(ServerErrorText.message(for: TurasServerError.httpError(statusCode: code)), message, "HTTP \(code)")
        }
        XCTAssertEqual(ServerErrorText.message(for: TurasServerError.invalidURL), "Server error. Retrying...")
        XCTAssertEqual(ServerErrorText.message(for: URLError(.notConnectedToInternet)), "No internet connection. Check your network.")
        XCTAssertEqual(ServerErrorText.message(for: URLError(.networkConnectionLost)), "No internet connection. Check your network.")
        for code in [URLError.timedOut, .cannotConnectToHost, .cannotFindHost, .secureConnectionFailed] {
            XCTAssertEqual(ServerErrorText.message(for: URLError(code)), "Can't reach Turas. Retrying...", "the phone is online; the server did not answer")
        }
        XCTAssertEqual(ServerErrorText.message(for: NSError(domain: "other", code: 1)), "Something went wrong. Retrying...")
        XCTAssertTrue(ServerErrorText.isCancellation(CancellationError()))
        XCTAssertTrue(ServerErrorText.isCancellation(URLError(.cancelled)))
        XCTAssertFalse(ServerErrorText.isCancellation(URLError(.timedOut)))
    }
}
