import XCTest
@testable import Turas

/// The spec's worked examples (docs/superpowers/specs/2026-12-19-saved-journeys-design.md):
/// way A, the 14 from Ballinteer Pk to Dundrum Luas (2 min walk) then the
/// Green Line to St. Stephen's Green; way B, the 116 to Balally (4 min walk)
/// then the Green Line.
final class ConnectionPlannerTests: XCTestCase {
    private typealias Planner = ConnectionPlanner

    /// Sat 19 Dec 2026, 21:00 in Dublin (UTC in winter).
    private let nine = Date(timeIntervalSince1970: 1_797_714_000)

    /// 21:mm:ss, or past 22:00 with minutes over 59.
    private func at(_ minutes: Int, _ seconds: Int = 0) -> Date {
        nine.addingTimeInterval(TimeInterval(minutes * 60 + seconds))
    }

    private func ride(_ trip: String, _ depart: Date, _ arrive: Date, source: DepartureSource = .live,
                      arriveSource: DepartureSource? = nil, basis: Ride.Basis = .trip,
                      cancelled: Bool = false, untracked: Bool = false) -> Ride {
        Ride(tripId: trip, cancelled: cancelled, untracked: untracked,
             depart: Ride.Departure(at: depart, source: source),
             arrive: Ride.Arrival(at: arrive, source: arriveSource ?? source, basis: basis))
    }

    /// A Luas forecast tram: live departure, timetabled ride time.
    private func tram(_ trip: String, _ depart: Date, ride minutes: Int = 15, forecast: Bool = true) -> Ride {
        ride(trip, depart, depart.addingTimeInterval(TimeInterval(minutes * 60)),
             source: forecast ? .live : .timetable, arriveSource: .timetable, basis: forecast ? .runTime : .trip)
    }

    private func leg(_ rides: [Ride], mode: TransportMode = .bus, fetched: Date? = nil) -> Planner.Leg {
        Planner.Leg(rides: rides, mode: mode, fetchedAt: fetched ?? at(43))
    }

    /// Green Line trams at Dundrum: 21:54, 22:02, 22:09, 22:16.
    private var dundrumTrams: [Ride] {
        [tram("G1", at(54)), tram("G2", at(62)), tram("G3", at(69)), tram("G4", at(76))]
    }

    /// The spec's 14: 6088_3824 leaves Ballinteer Pk 21:49:09 and reaches
    /// Dundrum Luas 21:54:24, both live.
    private var fourteen: Ride { ride("6088_3824", at(49, 9), at(54, 24)) }

    private func wayA(_ first: [Ride]? = nil, trams: [Ride]? = nil, walkToStart: TimeInterval? = 0, fetched: Date? = nil) -> Planner.Way {
        Planner.Way(id: "A", legs: [leg(first ?? [fourteen], fetched: fetched), leg(trams ?? dundrumTrams, mode: .luas, fetched: fetched)],
                    walks: [120], walkToStart: walkToStart)
    }

    // MARK: - Need

    func testNeedTableForLiveTimes() {
        let cases: [(TimeInterval, Int)] = [(-30, 2), (0, 2), (179, 2), (180, 3), (419, 3), (420, 4), (719, 4), (720, 6), (1199, 6), (1200, 6), (3600, 6)]
        for (lead, minutes) in cases {
            XCTAssertEqual(Planner.need(source: .live, untracked: false, arrivingIn: lead), TimeInterval(minutes * 60), "live \(lead) s out")
        }
    }

    func testRealtimeWantsAMinuteMoreAndTimetableSix() {
        XCTAssertEqual(Planner.need(source: .realtime, untracked: false, arrivingIn: 60), 3 * 60)
        XCTAssertEqual(Planner.need(source: .realtime, untracked: false, arrivingIn: 600), 5 * 60)
        XCTAssertEqual(Planner.need(source: .realtime, untracked: false, arrivingIn: 1500), 7 * 60)
        XCTAssertEqual(Planner.need(source: .timetable, untracked: false, arrivingIn: 60), 6 * 60)
        XCTAssertEqual(Planner.need(source: .timetable, untracked: false, arrivingIn: 600), 6 * 60)
        XCTAssertEqual(Planner.need(source: .timetable, untracked: false, arrivingIn: 1500), 6 * 60)
        XCTAssertEqual(Planner.need(source: .live, untracked: true, arrivingIn: 60), 6 * 60, "untracked counts as timetable")
    }

    func testTramsKeepTimeSoAChangeAfterOneNeedsLess() {
        let forecast = tram("G", at(62))
        let timetable = tram("G", at(62), forecast: false)
        for now in [at(60), at(43), at(0)] {
            XCTAssertEqual(Planner.need(after: forecast, mode: .luas, now: now), 3 * 60, "forecast departure, run time arrival")
            XCTAssertEqual(Planner.need(after: timetable, mode: .luas, now: now), 4 * 60, "a timetable tram past the forecast")
        }
        XCTAssertEqual(Planner.need(after: forecast, mode: .bus, now: at(0)), 6 * 60, "not a tram: the timetable rule")
        XCTAssertEqual(Planner.Leg(RidesResponse(from: RideStop(id: "a", name: "a"), to: RideStop(id: "b", name: "b"),
                                                 mode: .luas, rides: []), fetchedAt: at(0)).mode, .luas)
    }

    func testAChangeAfterATimetableTramNeedsFourMinutes() throws {
        // 14 → Green 22:02 (past the forecast: timetable, 22:17) → 1 min walk → the 15 at 22:22.
        let trams = [tram("G1", at(54), forecast: false), tram("G2", at(62), forecast: false)]
        let buses = [ride("15a", at(82), at(97)), ride("15b", at(90), at(105))]
        let way = Planner.Way(id: "C", legs: [leg([fourteen]), leg(trams, mode: .luas), leg(buses)], walks: [120, 60], walkToStart: 0)
        let change = try XCTUnwrap(Planner.plan(way, now: at(43, 9)).0.connections.first?.changes.last)
        XCTAssertEqual(change.need, 4 * 60)
        XCTAssertEqual(change.slack, 4 * 60)
        XCTAssertEqual(change.verdict, .enough)
    }

    // MARK: - Pairing

    func testTheFourteenMissesTheTramItArrivesForAndMakesTheNext() throws {
        // At 21:43:09 the 14 leaves in 6 min; its arrival is 11 min off (live: 4 min need).
        let plan = Planner.plan(wayA(), now: at(43, 9)).0
        let connection = try XCTUnwrap(plan.connections.first)
        XCTAssertNil(plan.empty)

        XCTAssertEqual(connection.rides.map(\.tripId), ["6088_3824", "G2"])
        XCTAssertEqual(connection.leaveBy, at(49, 9))
        XCTAssertEqual(connection.arrive, at(77))
        XCTAssertTrue(connection.arrivalIsApproximate, "a forecast tram's run time: ~22:17")
        let change = try XCTUnwrap(connection.changes.first)
        XCTAssertEqual(change.ready, at(56, 24), "arrival plus the 2 min walk")
        XCTAssertEqual(change.slack, 5 * 60 + 36)
        XCTAssertEqual(change.slackMinutes, 5)
        XCTAssertEqual(change.need, 4 * 60)
        XCTAssertEqual(change.verdict, .enough)
        XCTAssertEqual(change.missed?.tripId, "G1", "misses the 21:54")
        XCTAssertEqual(change.fallback?.tripId, "G3")
        XCTAssertNil(connection.ifMissed)
        XCTAssertEqual(Planner.plan([wayA()], now: at(43, 9)).best, connection)
    }

    func testAFartherArrivalNeedsMoreAndTheSameChangeTurnsTight() throws {
        // At 21:41 the arrival is 13 min off: 6 min need, 5:36 slack.
        let connection = try XCTUnwrap(Planner.plan(wayA(), now: at(41)).0.connections.first)
        let change = try XCTUnwrap(connection.changes.first)
        XCTAssertEqual(change.need, 6 * 60)
        XCTAssertEqual(change.verdict, .tight)
        XCTAssertEqual(change.fallback?.tripId, "G3", "else 22:09")
        XCTAssertEqual(connection.ifMissed, at(84), "the 22:09 tram arrives 22:24")
        XCTAssertNil(Planner.plan([wayA()], now: at(41)).best, "a tight connection is never best")
    }

    func testMissedOnlyWithinThreeMinutesBeforeReady() throws {
        // Ready 21:56:24; a tram at 21:53:24 is in the window, one at 21:53:23 is not.
        let inside = [tram("G0", at(53, 24)), tram("G2", at(62))]
        let outside = [tram("G0", at(53, 23)), tram("G2", at(62))]
        XCTAssertEqual(Planner.plan(wayA(trams: inside), now: at(43, 9)).0.connections.first?.changes.first?.missed?.tripId, "G0")
        XCTAssertNil(Planner.plan(wayA(trams: outside), now: at(43, 9)).0.connections.first?.changes.first?.missed)
        let cancelled = [tram("G0", at(55)), ride("G1", at(56), at(71), cancelled: true), tram("G2", at(62))]
        XCTAssertEqual(Planner.plan(wayA(trams: cancelled), now: at(43, 9)).0.connections.first?.changes.first?.missed?.tripId, "G0",
                       "a cancelled tram is not missed")
    }

    func testARideLeavingAsTheUserIsReadyIsCaught() throws {
        let trams = [tram("G1", at(56, 24)), tram("G2", at(62))]
        let change = try XCTUnwrap(Planner.plan(wayA(trams: trams, fetched: at(48)), now: at(48)).0.connections.first?.changes.first)
        XCTAssertEqual(change.slack, 0)
        XCTAssertEqual(change.verdict, .tight, "0 ≤ slack < need")
        XCTAssertEqual(change.fallback?.tripId, "G2")
    }

    func testCancelledRidesNeverPair() throws {
        let cancelledBus = ride("6088_3825", at(49, 9), at(54, 24), cancelled: true)
        let later = ride("6088_3826", at(64), at(69))
        let plan = Planner.plan(wayA([cancelledBus, later]), now: at(43)).0
        XCTAssertEqual(plan.connections.map { $0.rides[0].tripId }, ["6088_3826"])

        let trams = [tram("G1", at(54)), ride("G2", at(62), at(77), cancelled: true), tram("G3", at(69)), tram("G4", at(76))]
        let connection = try XCTUnwrap(Planner.plan(wayA(trams: trams), now: at(43, 9)).0.connections.first)
        XCTAssertEqual(connection.rides[1].tripId, "G3")
        XCTAssertEqual(connection.changes[0].fallback?.tripId, "G4", "nor are they fallen back on")
    }

    func testRidesThatCannotBeReachedInTimeAreLeftOut() {
        let rides = [ride("a", at(44), at(49)), ride("b", at(46), at(51)), ride("c", at(55), at(60))]
        let trams = [tram("G1", at(52)), tram("G2", at(54)), tram("G3", at(65))]
        // A 3 min walk to the stop at 21:42:30: the 21:44 bus cannot be
        // caught, the 21:46 can (leave by 21:43), the 21:55 easily.
        let walking = Planner.plan(wayA(rides, trams: trams, walkToStart: 180), now: at(42, 30)).0
        XCTAssertEqual(walking.connections.map { $0.rides[0].tripId }, ["b", "c"])
        XCTAssertEqual(walking.connections.first?.leaveBy, at(43))

        // With no walk known, anything leaving from 30 s ago; no leave time.
        let unknown = Planner.plan(wayA(rides, trams: trams, walkToStart: nil), now: at(44, 30)).0
        XCTAssertEqual(unknown.connections.map { $0.rides[0].tripId }, ["a", "b", "c"])
        XCTAssertNil(unknown.connections.first?.leaveBy)
        XCTAssertEqual(Planner.plan(wayA(rides, trams: trams, walkToStart: nil), now: at(44, 31)).0.connections.map { $0.rides[0].tripId }, ["b", "c"])
    }

    func testALaterLeaveToTheSameTramReplacesTheEarlier() {
        // A slow 21:46 and the 21:49 both make the 22:02 with time to spare:
        // leave later, same result.
        let rides = [ride("a", at(46), at(55, 30)), ride("b", at(49, 9), at(54, 24))]
        let trams = [tram("G1", at(54)), tram("G2", at(62)), tram("G3", at(69))]
        let plan = Planner.plan(wayA(rides, trams: trams), now: at(45)).0
        XCTAssertEqual(plan.connections.first?.changes.first?.verdict, .enough)
        XCTAssertEqual(plan.connections.map { $0.rides.map(\.tripId) }, [["b", "G2"]])
    }

    func testATightLaterLeaveDoesNotReplaceOneWithTimeToSpare() {
        // The 21:44 reaches Dundrum 21:49 (ready 21:51) and makes the 22:02
        // with 11 min; the 21:52 reaches it 21:58 (ready 22:00), 2 min: tight.
        let rides = [ride("a", at(44), at(49)), ride("b", at(52), at(58))]
        let trams = [tram("G2", at(62)), tram("G3", at(69))]
        let plan = Planner.plan(wayA(rides, trams: trams), now: at(40)).0
        XCTAssertEqual(plan.connections.map { $0.rides.map(\.tripId) }, [["a", "G2"]])
        XCTAssertEqual(plan.connections.first?.changes.first?.verdict, .enough)
    }

    func testTwoTightLeavesKeepTheOneWithMoreSlack() {
        // 3:30 to spare against 6 s: the later one is not the same result.
        let rides = [ride("a", at(52), at(56, 30)), ride("b", at(55), at(59, 54))]
        let trams = [tram("G2", at(62)), tram("G3", at(69))]
        let plan = Planner.plan(wayA(rides, trams: trams), now: at(40), wasTight: []).0
        XCTAssertEqual(plan.connections.map { $0.rides.map(\.tripId) }, [["a", "G2"]])
        // One that overtakes: later and more to spare.
        let overtaking = [ride("a", at(52), at(58)), ride("b", at(53), at(57))]
        XCTAssertEqual(Planner.plan(wayA(overtaking, trams: trams), now: at(40)).0.connections.map { $0.rides.map(\.tripId) }, [["b", "G2"]])
    }

    func testALessCertainLaterLeaveDoesNotReplaceALiveOne() {
        // The review's case: a live bus in 3 min, an untracked (or
        // timetable) one in 6, both in time for the same tram.
        let live = ride("live", at(3), at(9))
        let trams = [tram("G1", at(20)), tram("G2", at(27))]
        for later in [ride("ghost", at(6), at(12), source: .timetable, untracked: true), ride("paper", at(6), at(12), source: .timetable)] {
            let plan = Planner.plan([wayA([live, later], trams: trams, fetched: at(0))], now: at(0))
            XCTAssertEqual(plan.ways[0].connections.map { $0.rides.map(\.tripId) }, [["live", "G1"]], later.tripId)
            XCTAssertEqual(plan.best?.rides.first?.tripId, "live")
        }
        // The other way round: the live one replaces the untracked.
        let ghost = ride("ghost", at(3), at(9), source: .timetable, untracked: true)
        let plan = Planner.plan([wayA([ghost, ride("live", at(6), at(12))], trams: trams, fetched: at(0))], now: at(0))
        XCTAssertEqual(plan.ways[0].connections.map { $0.rides.map(\.tripId) }, [["live", "G1"]])
    }

    func testALaterTimetableTramReplacesAForecastOne() {
        // The review's case: tram then bus. Trams keep time, so the later
        // one, still past the forecast, gives the same result.
        let trams = Planner.Leg(rides: [tram("G1", at(33)), tram("G2", at(43), forecast: false)], mode: .luas, fetchedAt: at(0))
        let bus = Planner.Leg(rides: [ride("b", at(65), at(80))], fetchedAt: at(0))
        let plan = Planner.plan([Planner.Way(id: "L", legs: [trams, bus], walks: [60])], now: at(0))
        XCTAssertEqual(plan.ways[0].connections.map { $0.rides.map(\.tripId) }, [["G2", "b"]])
        XCTAssertEqual(plan.best?.rides.first?.tripId, "G2")
    }

    /// The third review's case: the estimated bus took the live one's place,
    /// and best then moved to a live bus for the next tram.
    func testAnEstimatedBusDoesNotReplaceALiveOne() {
        let live = ride("live", at(3), at(9))
        let estimated = ride("estimated", at(6), at(12), source: .realtime)
        let later = ride("later", at(17), at(22))
        let trams = [tram("G1", at(22)), tram("G2", at(31))]
        let plan = Planner.plan([wayA([live, estimated, later], trams: trams, fetched: at(0))], now: at(0))
        XCTAssertEqual(plan.ways[0].connections.map { $0.rides.map(\.tripId) }, [["live", "G1"], ["later", "G2"]])
        XCTAssertEqual(plan.best?.rides.first?.tripId, "live")

        let first = ride("first", at(3), at(9), source: .realtime)
        let second = ride("second", at(6), at(12))
        let other = Planner.plan([wayA([first, second], trams: trams, fetched: at(0))], now: at(0))
        XCTAssertEqual(other.ways[0].connections.map { $0.rides[0].tripId }, ["second"], "a later live bus does replace an estimated one")
    }

    func testAMissingBusDoesNotReplaceOneNotDueOutYet() {
        let paper = ride("paper", at(3), at(9), source: .timetable)
        let ghost = ride("ghost", at(6), at(12), source: .timetable, untracked: true)
        let plan = Planner.plan([wayA([paper, ghost], trams: [tram("G1", at(20)), tram("G2", at(27))], fetched: at(0))], now: at(0))
        XCTAssertEqual(plan.ways[0].connections.map { $0.rides.map(\.tripId) }, [["paper", "G1"]])
        XCTAssertEqual(plan.best?.rides.first?.tripId, "paper")
    }

    func testTheRowsAlwaysHoldEachWaysBest() throws {
        // Three tight buses, then one with time to spare.
        let buses = [ride("a", at(5), at(10)), ride("b", at(15), at(20)), ride("c", at(25), at(30)), ride("d", at(35), at(40))]
        let trams = [tram("G1", at(13)), tram("G2", at(23)), tram("G3", at(33)), tram("G4", at(55))]
        let plan = Planner.plan([wayA(buses, trams: trams, fetched: at(0))], now: at(0))
        XCTAssertEqual(plan.best?.rides.first?.tripId, "d")
        XCTAssertEqual(plan.rows(perWay: 3).map { $0.rides[0].tripId }, ["a", "b", "d"], "the best in place of the third")
        XCTAssertEqual(plan.rows(perWay: 4).count, 4)
    }

    /// The card shows one connection per way: for the best way, the journey's best.
    func testTheBestWayShowsTheJourneysBest() throws {
        // Alone, way A's timetable bus (arrives 50) gives way to its live one
        // (60, within 10 min). Way B's live arrival at 45 is best overall.
        let trams = [tram("G1", at(35)), tram("G2", at(45))]
        let a = wayA([ride("paper", at(15), at(20), source: .timetable), ride("live", at(27), at(34))], trams: trams, fetched: at(0))
        let b = Planner.Way(id: "B", legs: [leg([ride("sure", at(16), at(18))], fetched: at(0)), leg([tram("B1", at(30))], mode: .luas, fetched: at(0))], walks: [60])
        let plan = Planner.plan([a, b], now: at(0))
        XCTAssertEqual(plan.best?.wayId, "B")
        XCTAssertEqual(plan.ways[0].shown?.rides[0].tripId, "live")
        XCTAssertEqual(plan.ways[1].shown, plan.best)
    }

    /// Random timetables: whatever comes, the best is never tight, never a
    /// missing bus while another connection is not tight, never over 10 min
    /// after the earliest that counts, and always listed and on its card.
    func testBestHoldsItsRulesOnRandomTimetables() {
        var seed: UInt64 = 12
        func random(_ range: ClosedRange<Int>) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
        }
        for run in 0..<3_000 {
            let ways = (0..<2).map { way in
                var minute = random(0...10)
                let buses = (0..<8).map { index in
                    minute += random(3...15)
                    let source = [DepartureSource.live, .realtime, .timetable][random(0...2)]
                    return ride("\(way)b\(index)", at(minute), at(minute + random(4...9)), source: source,
                                cancelled: random(0...9) == 0, untracked: source == .timetable && random(0...2) == 0)
                }
                var next = random(5...15)
                let trams = (0..<12).map { index in
                    next += random(4...15)
                    return tram("\(way)t\(index)", at(next), forecast: index < 4)
                }
                return Planner.Way(id: "\(way)", legs: [leg(buses, fetched: at(0)), leg(trams, mode: .luas, fetched: at(0))], walks: [120], walkToStart: 60)
            }
            let plan = Planner.plan(ways, now: at(0))
            let possible = plan.ways.flatMap(\.connections).filter { !$0.isTight }
            guard let best = plan.best else {
                XCTAssertTrue(possible.isEmpty, "run \(run)")
                continue
            }
            let present = possible.filter { !$0.rides.contains(where: \.untracked) }
            XCTAssertFalse(best.isTight, "run \(run)")
            if let earliest = present.map(\.arrive).min() {
                XCTAssertFalse(best.rides.contains(where: \.untracked), "run \(run)")
                XCTAssertLessThanOrEqual(best.arrive.timeIntervalSince(earliest), 10 * 60, "run \(run)")
            }
            // Any bus alone: what it reaches is still listed, as surely.
            for (way, planned) in zip(ways, plan.ways) {
                for bus in way.legs[0]?.rides ?? [] {
                    let alone = Planner.Way(id: way.id, legs: [leg([bus], fetched: at(0)), way.legs[1]], walks: way.walks, walkToStart: way.walkToStart)
                    guard let connection = Planner.plan([alone], now: at(0)).ways[0].connections.first else { continue }
                    XCTAssertTrue(planned.connections.contains { kept in
                        kept.rides.last == connection.rides.last && kept.unsureLegs.count <= connection.unsureLegs.count
                            && (kept.unsureLegs.count < connection.unsureLegs.count || kept.estimatedLegs <= connection.estimatedLegs)
                    }, "run \(run): \(bus.tripId) went, and nothing as sure reaches its tram")
                }
            }
            let rows = plan.rows(perWay: 3)
            for way in plan.ways {
                if let shown = way.shown { XCTAssertTrue(rows.contains(shown), "run \(run): the card's connection is listed") }
                XCTAssertLessThanOrEqual(rows.filter { $0.wayId == way.wayId }.count, 3)
                if way.wayId == best.wayId { XCTAssertEqual(way.shown, best, "run \(run)") }
            }
        }
    }

    func testNeitherReplacesTheOtherWhenOneIsSurerAndTheOtherRoomier() {
        // Untracked with 9 min to spare, then live but tight: both show.
        let rides = [ride("ghost", at(3), at(9), source: .timetable, untracked: true), ride("live", at(11), at(17))]
        let plan = Planner.plan([wayA(rides, trams: [tram("G1", at(20)), tram("G2", at(27))], fetched: at(0))], now: at(0))
        XCTAssertEqual(plan.ways[0].connections.map { $0.rides.map(\.tripId) }, [["ghost", "G1"], ["live", "G1"]])
        XCTAssertTrue(plan.ways[0].connections[1].isTight)
    }

    func testAnUntrackedBusOrTrainOnAnyLegIsNotSureAndNotBestWhileATrackedOneIs() throws {
        // Tram then an untracked bus, 10 min to change, against a live way
        // arriving 20 min later.
        let trams = Planner.Leg(rides: [tram("G", at(45))], mode: .luas, fetchedAt: at(43))
        let ghostBus = Planner.Leg(rides: [ride("ghost", at(72), at(80), source: .timetable, untracked: true)], fetchedAt: at(43))
        let unsure = Planner.Way(id: "U", legs: [trams, ghostBus], walks: [120])
        let liveBus = Planner.Leg(rides: [ride("live", at(80), at(100))], fetchedAt: at(43))
        let tracked = Planner.Way(id: "T", legs: [trams, liveBus], walks: [120])

        let both = Planner.plan([unsure, tracked], now: at(43))
        let connection = try XCTUnwrap(both.ways[0].connections.first)
        XCTAssertEqual(connection.changes.first?.verdict, .enough)
        XCTAssertEqual(connection.unsureLegs, [1])
        XCTAssertFalse(connection.isSure)
        XCTAssertEqual(both.best?.wayId, "T", "a bus that is out exists")
        XCTAssertEqual(Planner.plan([unsure], now: at(43)).best?.wayId, "U", "the only one there is")
        // A timetable tram past the forecast is not held against a way.
        let lateTram = wayA(trams: [tram("G9", at(66), forecast: false)])
        XCTAssertEqual(Planner.plan([lateTram], now: at(43)).ways[0].connections.first?.isSure, true)
    }

    func testATightChangeSaysWhyWhenItIsNotObvious() throws {
        func reason(_ first: Ride, tramAt: Date, now: Date) throws -> Planner.TightReason? {
            let way = wayA([first], trams: [tram("G", tramAt)], fetched: now)
            let change = try XCTUnwrap(Planner.plan([way], now: now).ways[0].connections.first?.changes.first)
            XCTAssertEqual(change.verdict, .tight)
            return change.reason
        }
        // Realtime without a vehicle, 11+ min out: 6 min is not its 7.
        XCTAssertEqual(try reason(ride("r", at(16), at(24), source: .realtime), tramAt: at(32), now: at(0)), .notTracked)
        XCTAssertEqual(try reason(ride("t", at(16), at(24), source: .timetable), tramAt: at(31), now: at(0)), .notTracked)
        XCTAssertEqual(try reason(ride("l", at(16), at(24)), tramAt: at(31), now: at(0)), .tooEarly, "live, 24 min off, 5 min")
        XCTAssertNil(try reason(ride("l", at(1), at(2)), tramAt: at(5), now: at(0)), "1 min is plainly tight")
    }

    func testAfterATramATightChangeSaysItIsNotForecastYet() throws {
        let way = Planner.Way(id: "L", legs: [
            Planner.Leg(rides: [tram("G", at(45), forecast: false)], mode: .luas, fetchedAt: at(43)),
            Planner.Leg(rides: [ride("b", at(65, 30), at(75))], fetchedAt: at(43)),
        ], walks: [120])
        let change = try XCTUnwrap(Planner.plan([way], now: at(43)).ways[0].connections.first?.changes.first)
        XCTAssertEqual(change.verdict, .tight, "3:30 of 4 min")
        XCTAssertEqual(change.reason, .notTracked)
    }

    // MARK: - Hysteresis

    func testATightChangeStaysTightUntilItClearsTheNeedBy30Seconds() throws {
        // Live, 4 min need (the arrival 7-12 min off). Slack 4:20.
        let trams = [tram("G2", at(60, 44)), tram("G3", at(69))]
        let way = wayA(trams: trams)
        let key = Planner.ChangeKey(wayId: "A", leg: 0, arriving: "6088_3824", departing: "G2")

        let fresh = Planner.plan([way], now: at(43, 9))
        XCTAssertEqual(fresh.ways[0].connections.first?.changes.first?.verdict, .enough, "never tight: 4:20 ≥ 4:00")
        XCTAssertTrue(fresh.tight.isEmpty)

        let stillTight = Planner.plan([way], now: at(43, 9), wasTight: [key])
        XCTAssertEqual(stillTight.ways[0].connections.first?.changes.first?.verdict, .tight, "tight last time, 20 s clear")
        XCTAssertEqual(stillTight.tight.count, 1)

        let cleared = Planner.plan([wayA(trams: [tram("G2", at(60, 54)), tram("G3", at(69))])], now: at(43, 9), wasTight: [key])
        XCTAssertEqual(cleared.ways[0].connections.first?.changes.first?.verdict, .enough, "30 s clear")
        XCTAssertTrue(cleared.tight.isEmpty)
    }

    func testTheTightSetIsHandedOnFromRunToRun() throws {
        // 21:41: 6 min need, 5:36 slack, tight. 21:43:09: 4 min need; slack
        // clears it by far more than 30 s, so no longer tight.
        let first = Planner.plan([wayA()], now: at(41))
        XCTAssertEqual(first.tight.map(\.departing), ["G2"])
        let next = Planner.plan([wayA()], now: at(43, 9), wasTight: first.tight)
        XCTAssertEqual(next.ways[0].connections.first?.changes.first?.verdict, .enough)
        XCTAssertTrue(next.tight.isEmpty)
    }

    func testATramThatMovesUpAnOrdinalKeepsItsTightMemory() {
        // Forecast trams are numbered by place: when the one ahead leaves,
        // the 22:00 goes from n = 2 to n = 1. Slack 4:20 of 4 min, tight before.
        let tight = Planner.plan([wayA(trams: [tram("luas-1", at(54)), tram("luas-2", at(60, 44)), tram("luas-3", at(69))])], now: at(41))
        XCTAssertEqual(tight.ways[0].connections.first?.isTight, true)
        let moved = [tram("luas-1", at(61, 0)), tram("luas-2", at(69))]
        let next = Planner.plan([wayA(trams: moved)], now: at(43, 9), wasTight: tight.tight)
        XCTAssertEqual(next.ways[0].connections.first?.changes.first?.slack, 4 * 60 + 36)
        let within = [tram("luas-1", at(60, 44)), tram("luas-2", at(69))]
        XCTAssertEqual(Planner.plan([wayA(trams: within)], now: at(43, 9), wasTight: tight.tight).ways[0].connections.first?.isTight, true,
                       "the same tram under a new number")
        // Another tram under the old number does not inherit it.
        let other = [tram("luas-2", at(64)), tram("luas-3", at(71))]
        let key = Planner.ChangeKey(wayId: "A", leg: 0, arriving: "6088_3824", departing: "luas-2", departingTram: at(60, 44))
        XCTAssertEqual(Planner.plan([wayA(trams: other)], now: at(43, 9), wasTight: [key]).tight, [])
    }

    // MARK: - Verdicts and best

    func testATightChangeWithoutFallbackSaysSo() throws {
        let trams = [tram("G2", at(57))]
        let connection = try XCTUnwrap(Planner.plan(wayA(trams: trams), now: at(43, 9)).0.connections.first)
        XCTAssertEqual(connection.changes.first?.verdict, .tight)
        XCTAssertNil(connection.changes.first?.fallback)
        XCTAssertNil(connection.ifMissed)
    }

    /// Mon 21 Dec, the spec's journey view at 07:24.
    private var mondayMorning: (now: Date, a: Planner.Way, b: Planner.Way) {
        let seven = at(2_040) // Mon 07:00, 34 h on
        func t(_ minutes: Int) -> Date { seven.addingTimeInterval(TimeInterval(minutes * 60)) }
        let now = t(24)
        func fetched(_ rides: [Ride], _ at: Date) -> Planner.Leg { Planner.Leg(rides: rides, fetchedAt: at) }
        // Way A: 14 at 07:30 (live, Dundrum 07:35) → Green 07:43 → 07:58,
        // 14 at 07:57 (timetable, Dundrum 08:03) → Green 08:07 → 08:22.
        let a = Planner.Way(id: "A", legs: [
            fetched([ride("14a", t(30), t(35)), ride("14b", t(57), t(63), source: .timetable)], now),
            fetched([tram("Ga", t(43)), tram("Gb", t(51)), tram("Gc", t(59)), tram("Gd", t(67), forecast: false), tram("Ge", t(75), forecast: false)], now),
        ], walks: [120], walkToStart: 180)
        // Way B: 116 at 07:46 (realtime, Balally 07:55, 6 min need), 4 min
        // walk, Green from Balally 08:01 → 08:19, else 08:09 → 08:27.
        let b = Planner.Way(id: "B", legs: [
            fetched([ride("116", t(46), t(55), source: .realtime)], now),
            fetched([tram("Bx", t(57), ride: 18), tram("Ba", t(61), ride: 18), tram("Bb", t(69), ride: 18, forecast: false)], now),
        ], walks: [240], walkToStart: 180)
        return (now, a, b)
    }

    func testTheMondayMorningJourneyView() throws {
        let (now, a, b) = mondayMorning
        let plan = Planner.plan([a, b], now: now)
        let seven = now.addingTimeInterval(-24 * 60)
        func t(_ minutes: Int) -> Date { seven.addingTimeInterval(TimeInterval(minutes * 60)) }

        XCTAssertEqual(plan.byArrival.map { $0.rides.map(\.tripId) }, [["14a", "Ga"], ["116", "Ba"], ["14b", "Gd"]])
        let viaDundrum = plan.byArrival[0]
        XCTAssertEqual(viaDundrum.leaveBy, t(27))
        XCTAssertEqual(viaDundrum.changes[0].slack, 6 * 60)
        XCTAssertEqual(viaDundrum.changes[0].verdict, .enough, "live, 11 min off: 4 min need")
        XCTAssertEqual(plan.best, viaDundrum)

        let viaBalally = plan.byArrival[1]
        XCTAssertEqual(viaBalally.leaveBy, t(43))
        XCTAssertEqual(viaBalally.changes[0].slackMinutes, 2)
        XCTAssertEqual(viaBalally.changes[0].need, 7 * 60, "realtime, 31 min off")
        XCTAssertEqual(viaBalally.changes[0].verdict, .tight)
        XCTAssertEqual(viaBalally.changes[0].missed?.tripId, "Bx")
        XCTAssertEqual(viaBalally.changes[0].fallback?.tripId, "Bb", "else 08:09")
        XCTAssertEqual(viaBalally.ifMissed, t(87), "arriving 08:27 instead")

        let later = plan.byArrival[2]
        XCTAssertEqual(later.uncertainLegs, 2, "a timetabled bus and a timetabled tram")
        XCTAssertEqual(later.changes[0].need, 6 * 60)
        XCTAssertEqual(later.changes[0].verdict, .tight, "08:03 + 2 = 08:05, 2 min before the 08:07")
        XCTAssertEqual(plan.tight.map(\.wayId).sorted(), ["A", "B"])
    }

    func testATightConnectionArrivingEarlierIsNotBest() throws {
        let (now, a, b) = mondayMorning
        // Way A's only 14 at 07:52 (live, Dundrum 07:58) makes the 08:07,
        // arriving 08:22, sure; way B's tight 08:19 arrives earlier.
        let fourteen = Planner.Leg(rides: [ride("14c", now.addingTimeInterval(28 * 60), now.addingTimeInterval(34 * 60))], fetchedAt: now)
        let later = Planner.Way(id: "A", legs: [fourteen, a.legs[1]], walks: a.walks, walkToStart: a.walkToStart)
        let plan = Planner.plan([later, b], now: now)
        XCTAssertEqual(plan.byArrival.map(\.wayId), ["B", "A"])
        XCTAssertTrue(plan.byArrival[0].isTight)
        XCTAssertEqual(plan.best?.wayId, "A", "the tight one stays above it, not best")
        XCTAssertEqual(plan.best?.changes.first?.verdict, .enough)

        let allTight = Planner.plan([b], now: now)
        XCTAssertNil(allTight.best, "every connection is tight")
    }

    func testBestTiesGoToFewerTimetableLegsThenTheLaterLeave() {
        func connection(_ way: String, leave: Int, arrive: Int, bus: DepartureSource = .live, forecast: Bool = true) -> Planner.Connection {
            let first = ride("\(way)1", at(leave), at(leave + 5), source: bus)
            let second = tram("\(way)2", at(leave + 8), ride: arrive - leave - 8, forecast: forecast)
            return Planner.Connection(wayId: way, rides: [first, second], changes: [], leaveBy: nil, ifMissed: nil, judged: true, modes: [.bus, .luas])
        }
        let earliest = connection("A", leave: 40, arrive: 70, forecast: false)
        let tiedSure = connection("B", leave: 41, arrive: 72)
        let tiedLater = connection("C", leave: 43, arrive: 72)
        let tooLate = connection("D", leave: 50, arrive: 73)
        XCTAssertEqual(Planner.best(of: [earliest, tiedSure, tooLate])?.wayId, "B", "fewer timetable legs within 2 min")
        XCTAssertEqual(Planner.best(of: [earliest, tiedSure, tiedLater, tooLate])?.wayId, "C", "then the later leave")
        XCTAssertEqual(Planner.best(of: [earliest, tooLate])?.wayId, "A", "73 is more than 2 min after 70")
        XCTAssertNil(Planner.best(of: []))

    }

    /// A surer connection is preferred only when it arrives within 10 min of
    /// the earliest; a bus that should be out with nothing reporting is best
    /// only when every other connection is tight.
    func testBestPrefersASurerConnectionWithin10MinAndAMissingBusLast() {
        func connection(_ way: String, leave: Int, arrive: Int, _ source: DepartureSource = .live, untracked: Bool = false) -> Planner.Connection {
            let first = ride("\(way)1", at(leave), at(leave + 5), source: source, untracked: untracked)
            return Planner.Connection(wayId: way, rides: [first, tram("\(way)2", at(leave + 12), ride: arrive - leave - 12)], changes: [],
                                      leaveBy: nil, ifMissed: nil, judged: true, modes: [.bus, .luas])
        }
        func best(_ connections: Planner.Connection...) -> String? { Planner.best(of: connections)?.wayId }
        let paper = connection("paper", leave: 3, arrive: 35, .timetable)
        let ghost = connection("ghost", leave: 3, arrive: 30, .timetable, untracked: true)
        XCTAssertEqual(best(paper, connection("live", leave: 33, arrive: 65)), "paper", "the review's case: not half an hour later")
        XCTAssertEqual(best(paper, connection("live", leave: 13, arrive: 45)), "live", "10 min later, and surer")
        XCTAssertEqual(best(paper, connection("live", leave: 14, arrive: 46)), "paper", "11 min later")
        XCTAssertEqual(best(paper, connection("estimated", leave: 13, arrive: 45, .realtime)), "estimated", "surer than the timetable")
        XCTAssertEqual(best(connection("estimated", leave: 3, arrive: 35, .realtime), connection("live", leave: 13, arrive: 45)), "live")
        XCTAssertEqual(best(ghost, connection("live", leave: 60, arrive: 90)), "live", "a missing bus is best only alone")
        XCTAssertEqual(best(ghost, connection("late paper", leave: 60, arrive: 90, .timetable)), "late paper")
        XCTAssertEqual(best(ghost), "ghost")
        XCTAssertEqual(best(ghost, paper, connection("live", leave: 13, arrive: 45)), "live", "within 10 min of the paper one, the earliest that counts")
    }

    // MARK: - Untracked, stale

    func testAnUntrackedBusPairsWithSixMinutesNeedAndIsFlagged() throws {
        let ghost = ride("6088_3826", at(49), at(54), source: .timetable, untracked: true)
        let connection = try XCTUnwrap(Planner.plan(wayA([ghost], fetched: at(47)), now: at(47)).0.connections.first)
        XCTAssertEqual(connection.unsureLegs, [0], "No bus reporting")
        XCTAssertEqual(connection.uncertainLegs, 1)
        XCTAssertEqual(connection.changes[0].need, 6 * 60)
        XCTAssertEqual(connection.changes[0].verdict, .enough, "22:02 is 6 min after ready at 21:56")
    }

    func testDataOverTwoMinutesOldShowsTimesOnly() throws {
        let stale = Planner.plan([wayA(fetched: at(41))], now: at(43, 9))
        let connection = try XCTUnwrap(stale.ways[0].connections.first)
        XCTAssertFalse(connection.judged)
        XCTAssertNil(connection.changes[0].verdict)
        XCTAssertNil(connection.changes[0].missed)
        XCTAssertNil(Planner.plan([wayA(fetched: at(38))], now: at(41)).ways[0].connections.first?.ifMissed,
                     "tight at 21:41, but not judged on 3 min old data")
        XCTAssertEqual(connection.rides.map(\.tripId), ["6088_3824", "G2"], "the times stay")
        XCTAssertNil(stale.best)

        let justFresh = Planner.plan([wayA(fetched: at(41, 9))], now: at(43, 9))
        XCTAssertTrue(justFresh.ways[0].connections.first?.judged == true)
    }

    // MARK: - Three legs

    func testThreeLegsChainAndJudgeEachChangeByItsArrivingRide() throws {
        // 14 to Dundrum, Green to St. Stephen's Green (22:17 by run time,
        // timetable source: 6 min need), 1 min walk, then the 15 there.
        let buses = [ride("15a", at(76), at(91)), ride("15b", at(86), at(101)), ride("15c", at(100), at(115))]
        let way = Planner.Way(id: "C", legs: [leg([fourteen]), leg(dundrumTrams, mode: .luas), leg(buses)], walks: [120, 60], walkToStart: 0)
        let connection = try XCTUnwrap(Planner.plan(way, now: at(43, 9)).0.connections.first)

        XCTAssertEqual(connection.rides.map(\.tripId), ["6088_3824", "G2", "15b"])
        XCTAssertEqual(connection.changes.count, 2)
        XCTAssertEqual(connection.changes[1].ready, at(78))
        XCTAssertEqual(connection.changes[1].slack, 8 * 60)
        XCTAssertEqual(connection.changes[1].need, 3 * 60, "a forecast tram, 34 min off")
        XCTAssertEqual(connection.changes[1].verdict, .enough)
        XCTAssertEqual(connection.changes[1].missed?.tripId, "15a")
        XCTAssertEqual(connection.changes[1].fallback?.tripId, "15c")
        XCTAssertEqual(connection.arrive, at(101))
    }

    func testIfMissedPairsTheLaterLegsFromTheFallback() throws {
        // At 21:41 the first change is tight (6 min need); the 22:02 tram
        // makes the 15 at 22:20, but its fallback, the 22:09, arrives 22:24
        // and makes only the 22:40.
        let buses = [ride("15b", at(80), at(95)), ride("15c", at(100), at(115))]
        let way = Planner.Way(id: "C", legs: [leg([fourteen]), leg(dundrumTrams, mode: .luas), leg(buses)], walks: [120, 60], walkToStart: 0)
        let connection = try XCTUnwrap(Planner.plan(way, now: at(41)).0.connections.first)
        XCTAssertEqual(connection.rides.map(\.tripId), ["6088_3824", "G2", "15b"])
        XCTAssertEqual(connection.changes[0].verdict, .tight)
        XCTAssertEqual(connection.ifMissed, at(115))
    }

    // MARK: - Ways with nothing

    func testAWayWaitsForEveryLeg() {
        let way = Planner.Way(id: "A", legs: [leg([fourteen]), nil], walks: [120])
        XCTAssertEqual(Planner.plan(way, now: at(43)).0.empty, .waiting)
        XCTAssertEqual(Planner.plan(Planner.Way(id: "A", legs: [], walks: []), now: at(43)).0.empty, .waiting)
        let failing = Planner.Way(id: "A", legs: [leg([fourteen]), nil], walks: [120], failingLegs: [1])
        XCTAssertEqual(Planner.plan(failing, now: at(43)).0.empty, .failed(leg: 1))
    }

    func testALegNoLongerServedAsksForAnEdit() {
        let way = Planner.Way(id: "B", legs: [leg([fourteen]), Planner.Leg(rides: [], served: false, fetchedAt: at(43))], walks: [240])
        XCTAssertEqual(Planner.plan(way, now: at(43)).0.empty, .notServed(leg: 1))
    }

    func testNoMore116TodaySaysWhenTheNextIs() {
        let monday = at(2_086) // Mon 07:46, 34 h 46 min on
        let none = Planner.Leg(rides: [], nextDeparture: monday, fetchedAt: at(43))
        let way = Planner.Way(id: "B", legs: [none, leg(dundrumTrams)], walks: [240])
        let plan = Planner.plan([wayA(), way], now: at(43, 9))
        XCTAssertEqual(plan.ways[1].empty, Planner.EmptyReason.noRides(leg: 0, next: monday))
        XCTAssertTrue(plan.ways[1].connections.isEmpty)
        XCTAssertEqual(plan.best?.wayId, "A", "the other way still shows")
    }

    func testABusWithNoTramAfterItSaysWhichLegRunsOut() {
        let way = wayA(trams: [tram("G1", at(54))])
        XCTAssertEqual(Planner.plan(way, now: at(43, 9)).0.empty, .noRides(leg: 1, next: nil))
        let gone = wayA([ride("a", at(30), at(35))])
        XCTAssertEqual(Planner.plan(gone, now: at(43, 9)).0.empty, .noRides(leg: 0, next: nil), "left already")
    }

    func testARideTooSoonToWalkToOrCancelledSaysSo() {
        let next = [leg(dundrumTrams, mode: .luas)]
        // Leaves in 6 min, a 10 min walk away.
        let far = Planner.Way(id: "B", legs: [leg([ride("116", at(49), at(55))])] + next, walks: [240], walkToStart: 600)
        XCTAssertEqual(Planner.plan(far, now: at(43)).0.empty, .noneCatchable(leg: 0, tooLate: at(49), cancelled: []))
        let cancelled = Planner.Way(id: "B", legs: [leg([ride("116", at(49), at(55), cancelled: true)])] + next, walks: [240], walkToStart: 60)
        XCTAssertEqual(Planner.plan(cancelled, now: at(43)).0.empty, .noneCatchable(leg: 0, tooLate: nil, cancelled: [at(49)]))
        // The only tram to change to is cancelled.
        let noTram = wayA(trams: [ride("G2", at(62), at(77), cancelled: true)])
        XCTAssertEqual(Planner.plan(noTram, now: at(43, 9)).0.empty, .noneCatchable(leg: 1, tooLate: nil, cancelled: [at(62)]))
    }

    func testAServerWithoutJourneysAndTheAgeOfTheOldestAnswer() {
        let old = Planner.Way(id: "A", legs: [Planner.Leg(rides: [], fetchedAt: at(43), isSupported: false), leg(dundrumTrams)], walks: [120])
        XCTAssertEqual(Planner.plan(old, now: at(43)).0.empty, .unsupported)

        let mixed = Planner.Way(id: "A", legs: [leg([fourteen], fetched: at(33)), leg(dundrumTrams, fetched: at(43))], walks: [120])
        XCTAssertEqual(Planner.plan([mixed, wayA()], now: at(43)).staleSince, at(33), "the 14's, not the Green's")
        XCTAssertNil(Planner.plan([wayA()], now: at(43)).staleSince)
    }

    // MARK: - Walk to the start

    func testStartWalkFromTheUserWithin2KmElseTheSavedWalk() {
        XCTAssertEqual(Planner.startWalk(metresFromUser: 300, saved: 600), 300, "300 m × 1.3 at 1.33 m/s is 4.9 min: 5")
        XCTAssertEqual(Planner.startWalk(metresFromUser: 10, saved: nil), 60, "at least a minute")
        XCTAssertEqual(Planner.startWalk(metresFromUser: 2_000, saved: 600), 33 * 60)
        XCTAssertEqual(Planner.startWalk(metresFromUser: 2_001, saved: 600), 600, "too far: the saved walk")
        XCTAssertEqual(Planner.startWalk(metresFromUser: nil, saved: 600), 600)
        XCTAssertNil(Planner.startWalk(metresFromUser: nil, saved: nil))
    }
}
