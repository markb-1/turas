import XCTest
@testable import Turas

final class JourneyFormattingTests: XCTestCase {
    private typealias F = JourneyFormatting
    private typealias S = JourneySamples
    /// Sat 19 Dec 2026, 21:43:09 in Dublin.
    private let now = Date(timeIntervalSince1970: 1_797_714_000 + 43 * 60 + 9)

    private func at(_ minutes: Double) -> Date { Date(timeIntervalSince1970: 1_797_714_000 + minutes * 60) }

    /// The spec's card: the 14 at 21:49:09, Dundrum 21:54:24, the Green at
    /// 22:02 (misses the 21:54), ~22:17.
    private func plan(now: Date? = nil, fetched: Date? = nil, fourteen: Ride? = nil, walkToStart: TimeInterval = 180) -> ConnectionPlanner.Plan {
        let now = now ?? self.now
        let bus = fourteen ?? Ride(tripId: "6088_3824", depart: .init(at: at(49 + 9.0 / 60), delay: 489, source: .live),
                                   arrive: .init(at: at(54 + 24.0 / 60), source: .live))
        let trams = [54.0, 62, 69].map { minute in
            Ride(tripId: "G\(Int(minute))", headsign: "Broombridge", depart: .init(at: at(minute), source: .live),
                 arrive: .init(at: at(minute + 15), source: .timetable, basis: .runTime))
        }
        let way = ConnectionPlanner.Way(id: "A", legs: [ConnectionPlanner.Leg(rides: [bus], fetchedAt: fetched ?? now),
                                                        ConnectionPlanner.Leg(rides: trams, mode: .luas, fetchedAt: fetched ?? now)],
                                        walks: [120], walkToStart: walkToStart)
        return ConnectionPlanner.plan([way], now: now)
    }

    func testClocksAreDublinsAndRunTimesAreAbout() {
        XCTAssertEqual(F.clock(at(49 + 9.0 / 60)), "21:49")
        XCTAssertEqual(F.clock(at(77), approximate: true), "~22:17")
        XCTAssertEqual(F.clock(at(77), approximate: false), "22:17")
        let summer = Date(timeIntervalSince1970: 1_783_000_000) // 2026-07-02T13:46:40Z
        XCTAssertEqual(F.clock(summer), "14:46", "Irish summer time")
        XCTAssertEqual(F.dayAndClock(at(2_086)), "Mon 07:46")
    }

    func testLeaveText() {
        XCTAssertEqual(F.leaveText(now.addingTimeInterval(6 * 60), now: now), "leave in 6 min")
        XCTAssertEqual(F.leaveText(now.addingTimeInterval(59), now: now), "leave now")
        XCTAssertEqual(F.leaveText(now.addingTimeInterval(-20), now: now), "leave now")
        XCTAssertEqual(F.leaveText(at(130), now: now), "leave 23:10")
    }

    func testVerdictTexts() throws {
        let enough = try XCTUnwrap(plan(walkToStart: 0).ways[0].connections.first)
        XCTAssertEqual(F.verdictText(enough, way: S.viaDundrum), "misses the 21:54 · 5 min to change")

        let tight = try XCTUnwrap(plan(now: at(41), walkToStart: 0).ways[0].connections.first)
        XCTAssertEqual(F.verdictText(tight, way: S.viaDundrum), "misses the 21:54 · Tight · 5 min · too early to be sure · else the 22:09 tram")

        let stale = try XCTUnwrap(plan(fetched: now.addingTimeInterval(-121), walkToStart: 0).ways[0].connections.first)
        XCTAssertNil(F.verdictText(stale, way: S.viaDundrum), "times only")

        let ghost = Ride(tripId: "g", untracked: true, depart: .init(at: at(49), source: .timetable), arrive: .init(at: at(54), source: .timetable))
        let untracked = try XCTUnwrap(plan(fourteen: ghost, walkToStart: 0).ways[0].connections.first)
        XCTAssertEqual(F.verdictText(untracked, way: S.viaDundrum), "No bus reporting · misses the 21:54 · 6 min to change",
                       "a timetable bus needs 6 min, and has them")
    }

    func testVerdictsSayWhatNothingTracksAndWhyAChangeIsTight() throws {
        func connection(_ first: Ride, trams: [Double], now: Date) throws -> ConnectionPlanner.Connection {
            let rides = trams.map { Ride(tripId: "G\($0)", depart: .init(at: at($0), source: .live), arrive: .init(at: at($0 + 15), source: .timetable, basis: .runTime)) }
            let way = ConnectionPlanner.Way(id: "A", legs: [.init(rides: [first], fetchedAt: now), .init(rides: rides, mode: .luas, fetchedAt: now)], walks: [120])
            return try XCTUnwrap(ConnectionPlanner.plan([way], now: now).ways[0].connections.first)
        }
        func bus(_ source: DepartureSource, untracked: Bool = false) -> Ride {
            Ride(tripId: "b", untracked: untracked, depart: .init(at: at(16), source: source), arrive: .init(at: at(24), source: source))
        }
        let way = S.viaDundrum
        let realtime = try connection(bus(.realtime), trams: [32, 53], now: at(0))
        XCTAssertEqual(F.verdictText(realtime, way: way), "Tight · 6 min · bus not tracked yet · else the 21:53 tram")
        XCTAssertEqual(F.verdictText(realtime, way: way, short: true), "Tight · 6 min · bus not tracked yet · else the 21:53")
        let timetable = try connection(bus(.timetable), trams: [33], now: at(0))
        XCTAssertEqual(F.verdictText(timetable, way: way), "Bus not tracked yet · 7 min to change")
        let ghost = try connection(bus(.timetable, untracked: true), trams: [30], now: at(0))
        XCTAssertEqual(F.verdictText(ghost, way: way), "Tight · 4 min · no bus reporting · no later tram in the next 2 h")
        let label = F.accessibilityLabel(realtime, way: way, journeyName: "Town", isBest: false, now: at(0))
        XCTAssertTrue(label.contains("tight, 6 minutes to change, bus not tracked yet, else the 21:53 tram."), label)
    }

    func testALaterLegNothingReportsForSaysSo() throws {
        let tram = Ride(tripId: "G", depart: .init(at: at(45), source: .live), arrive: .init(at: at(60), source: .timetable, basis: .runTime))
        let ghost = Ride(tripId: "b", untracked: true, depart: .init(at: at(72), source: .timetable), arrive: .init(at: at(80), source: .timetable))
        let planned = ConnectionPlanner.Way(id: "A", legs: [.init(rides: [tram], mode: .luas, fetchedAt: now), .init(rides: [ghost], fetchedAt: now)], walks: [120])
        let way = Journey.Way(id: "A", legs: [S.greenFromDundrum, S.fourteen], walks: [120])
        let connection = try XCTUnwrap(ConnectionPlanner.plan([planned], now: now).ways[0].connections.first)
        XCTAssertEqual(F.verdictText(connection, way: way), "No bus reporting · 10 min to change")

        // Two buses: which one.
        let first = Ride(tripId: "a", depart: .init(at: at(45), source: .live), arrive: .init(at: at(50), source: .live))
        let buses = ConnectionPlanner.Way(id: "A", legs: [.init(rides: [first], fetchedAt: now), .init(rides: [ghost], fetchedAt: now)], walks: [120])
        let twoBuses = Journey.Way(id: "A", legs: [S.fourteen, S.oneSixteen], walks: [120])
        let other = try XCTUnwrap(ConnectionPlanner.plan([buses], now: now).ways[0].connections.first)
        XCTAssertEqual(F.verdictText(other, way: twoBuses), "No 116 reporting · 20 min to change")
    }

    func testOldTimesAreNeverSpokenAsLive() throws {
        let stale = try XCTUnwrap(plan(fetched: now.addingTimeInterval(-600), walkToStart: 0).ways[0].connections.first)
        let label = F.accessibilityLabel(stale, way: S.viaDundrum, journeyName: "Town", isBest: false, now: now)
        XCTAssertFalse(label.contains("live"), label)
        XCTAssertFalse(label.contains("minutes late"), label)
        XCTAssertTrue(label.hasPrefix("Via Dundrum Luas: leave at 21:49. 14 bus at 21:49, reaches"), "no countdown: \(label)")
        XCTAssertEqual(F.staleText(since: now.addingTimeInterval(-600), now: now), "Couldn't refresh · updated 10 min ago")
    }

    func testEmptyTexts() {
        let way = S.viaBalally
        XCTAssertEqual(F.emptyText(.waiting, way: way, now: now), "Loading…")
        XCTAssertEqual(F.emptyText(.notServed(leg: 0), way: way, now: now), "This stop is no longer in the timetable")
        XCTAssertEqual(F.emptyText(.noRides(leg: 0, next: at(2_086)), way: way, now: now), "No more today · next Mon 07:46")
        XCTAssertEqual(F.emptyText(.noRides(leg: 0, next: at(160)), way: way, now: now), "None in the next 2 h · next 23:40")
        XCTAssertEqual(F.emptyText(.noRides(leg: 0, next: nil), way: way, now: now), "No 116 in the next 2 h")
        XCTAssertEqual(F.emptyText(.noRides(leg: 1, next: nil), way: way, now: now), "No Green to change to in the next 2 h")
        XCTAssertEqual(F.emptyText(.noneCatchable(leg: 0, tooLate: at(49), cancelled: []), way: way, now: now), "Too late to catch the 21:49 bus")
        XCTAssertEqual(F.emptyText(.noneCatchable(leg: 0, tooLate: nil, cancelled: [at(49)]), way: way, now: now), "The 21:49 bus is cancelled")
        XCTAssertEqual(F.emptyText(.noneCatchable(leg: 0, tooLate: at(44), cancelled: [at(49)]), way: way, now: now),
                       "Too late to catch the 21:44 bus · the 21:49 is cancelled")
        XCTAssertEqual(F.emptyText(.noneCatchable(leg: 1, tooLate: nil, cancelled: [at(62), at(69)]), way: way, now: now), "The 22:02 tram and the next one are cancelled")
        XCTAssertEqual(F.emptyText(.noneCatchable(leg: 0, tooLate: at(44), cancelled: [at(49), at(59), at(69)]), way: way, now: now),
                       "Too late to catch the 21:44 bus · the 21:49 and the next 2 are cancelled")
        XCTAssertEqual(F.emptyText(.failed(leg: 0), way: way, now: now), "Couldn't refresh")
        // The badge names the route; read alone, the words do.
        for reason in [ConnectionPlanner.EmptyReason.noneCatchable(leg: 0, tooLate: at(49), cancelled: []), .noRides(leg: 0, next: at(160)), .failed(leg: 0)] {
            XCTAssertEqual(reason.leg, 0)
        }
        XCTAssertEqual(F.emptyLabel(.noneCatchable(leg: 0, tooLate: at(49), cancelled: []), way: way, now: now), "116 bus, too late to catch the 21:49 bus")
        XCTAssertEqual(F.emptyLabel(.noRides(leg: 0, next: at(160)), way: way, now: now), "116 bus, none in the next 2 h, next 23:40")
        XCTAssertEqual(F.emptyLabel(.noRides(leg: 0, next: nil), way: way, now: now), "No 116 in the next 2 h")
        XCTAssertEqual(F.emptyLabel(.waiting, way: way, now: now), "Loading…")
        // The 14's number is also in the time.
        XCTAssertEqual(F.emptyLabel(.noneCatchable(leg: 0, tooLate: at(-413), cancelled: []), way: S.viaDundrum, now: at(-412)),
                       "14 bus, too late to catch the 14:07 bus")
        XCTAssertEqual(F.emptyLabel(.noRides(leg: 0, next: nil), way: S.viaDundrum, now: at(-412)), "No 14 in the next 2 h")
        XCTAssertEqual(F.emptyText(.unsupported, way: way, now: now), "Journeys need a server update")
    }

    func testOneConnectionReadsAsOneSentence() throws {
        let connection = try XCTUnwrap(plan(walkToStart: 0).ways[0].connections.first)
        let label = F.accessibilityLabel(connection, way: S.viaDundrum, journeyName: "St. Stephen's Green", isBest: true,
                                         now: at(43 + 9.0 / 60))
        XCTAssertEqual(label, "Best way to St. Stephen's Green, via Dundrum Luas: leave in 6 minutes. 14 bus at 21:49, live, "
                       + "8 minutes late, reaches Dundrum Luas at 21:54. Misses the 21:54 tram. Green Line at 22:02, live, "
                       + "5 minutes to change. Arrive about 22:17.")

        let tight = try XCTUnwrap(plan(now: at(41), walkToStart: 0).ways[0].connections.first)
        let other = F.accessibilityLabel(tight, way: S.viaDundrum, journeyName: "St. Stephen's Green", isBest: false, now: at(41))
        XCTAssertTrue(other.hasPrefix("Via Dundrum Luas: leave in 8 minutes."), other)
        XCTAssertTrue(other.contains("Green Line at 22:02, live, tight, 5 minutes to change, too early to be sure, else the 22:09 tram."), other)
    }

    func testSpokenRoutes() {
        XCTAssertEqual(F.spokenRoute("14", mode: .bus), "14 bus")
        XCTAssertEqual(F.spokenRoute("Green", mode: .luas), "Green Line")
        XCTAssertEqual(F.spokenRoute("DART", mode: .train), "DART")
        XCTAssertEqual(F.spokenRoute("rail", mode: .train), "Train")
    }

    func testBarSegmentsRunFromTheWalkToTheArrival() throws {
        let connection = try XCTUnwrap(plan().ways[0].connections.first) // 3 min walk to the stop
        let segments = JourneyBar.segments(connection, walks: [120], now: now)
        XCTAssertEqual(segments.map(\.kind), [.walk, .ride(leg: 0), .walk, .wait, .ride(leg: 1)])
        XCTAssertEqual(segments[0].start, at(46 + 9.0 / 60), "3 min before 21:49:09")
        XCTAssertEqual(JourneyBar.segments(connection, walks: [120], now: at(47)).first?.start, at(47), "clipped to now")
        XCTAssertEqual(segments[0].end, at(49 + 9.0 / 60))
        XCTAssertEqual(segments[2].end, at(56 + 24.0 / 60), "2 min walk")
        XCTAssertEqual(segments[3].end, at(62), "wait for the 22:02")
        XCTAssertEqual(segments[4].end, at(77))
        XCTAssertEqual(JourneyBar.fraction(at(60), start: at(40), end: at(80)), 0.5)
        XCTAssertEqual(JourneyBar.fraction(at(90), start: at(40), end: at(80)), 1)
        XCTAssertEqual(JourneyBar.fraction(at(90), start: at(40), end: at(40)), 0)
    }
}
