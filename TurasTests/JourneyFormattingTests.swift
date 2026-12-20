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
        XCTAssertEqual(F.verdictText(enough, firstMode: .bus), "misses the 21:54 · 5 min to change")

        let tight = try XCTUnwrap(plan(now: at(41), walkToStart: 0).ways[0].connections.first)
        XCTAssertEqual(F.verdictText(tight, firstMode: .bus), "misses the 21:54 · Tight · 5 min · else 22:09")

        let stale = try XCTUnwrap(plan(fetched: now.addingTimeInterval(-121), walkToStart: 0).ways[0].connections.first)
        XCTAssertNil(F.verdictText(stale, firstMode: .bus), "times only")

        let ghost = Ride(tripId: "g", untracked: true, depart: .init(at: at(49), source: .timetable), arrive: .init(at: at(54), source: .timetable))
        let untracked = try XCTUnwrap(plan(fourteen: ghost, walkToStart: 0).ways[0].connections.first)
        XCTAssertEqual(F.verdictText(untracked, firstMode: .bus), "No bus reporting · misses the 21:54 · 6 min to change",
                       "a timetable bus needs 6 min, and has them")
    }

    func testEmptyTexts() {
        let way = S.viaBalally
        XCTAssertEqual(F.emptyText(.waiting, way: way, now: now), "Loading…")
        XCTAssertEqual(F.emptyText(.notServed(leg: 0), way: way, now: now), "This stop is no longer in the timetable")
        XCTAssertEqual(F.emptyText(.noRides(leg: 0, next: at(2_086)), way: way, now: now), "No more today · next Mon 07:46")
        XCTAssertEqual(F.emptyText(.noRides(leg: 0, next: at(160)), way: way, now: now), "None in the next 2 h · next 23:40")
        XCTAssertEqual(F.emptyText(.noRides(leg: 0, next: nil), way: way, now: now), "No 116 in the next 2 h")
        XCTAssertEqual(F.emptyText(.noRides(leg: 1, next: nil), way: way, now: now), "No Green to change to in the next 2 h")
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
        XCTAssertTrue(other.contains("Green Line at 22:02, live, tight, 5 minutes to change, else 22:09."), other)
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
