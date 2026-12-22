import CoreLocation
import XCTest
@testable import Turas

/// "Then…": the spec's five taps from route focus on the 14 at Ballinteer
/// Pk: Then…, Dundrum Luas, the Green towards Broombridge, St. Stephen's
/// Green, Save.
@MainActor
final class JourneyBuilderModelTests: XCTestCase {
    private typealias S = JourneySamples
    private var suiteName: String!
    private var defaults: UserDefaults!
    private let nearby = FakeNearbySource()
    private let stationSource = FakeStationSource()

    override func setUpWithError() throws {
        suiteName = "JourneyBuilderModelTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private let start = JourneyBuilderModel.PendingLeg(route: RouteRef(name: "14", agencyId: "1"), mode: .bus, direction: 0,
                                                       destinations: ["Dundrum Luas"], from: S.ballinteer)
    private let dundrumCastle = RouteStop(id: "8250DB002842", name: "Dundrum Castle", lat: 53.2874, lon: -6.2463, seq: 5, t: 300)
    private var dundrumLuasBus: RouteStop { RouteStop(id: S.dundrumBus.id, name: S.dundrumBus.name, lat: S.dundrumBus.lat, lon: S.dundrumBus.lon, seq: 6, t: 400) }

    /// The Green inbound: Dundrum's inbound platform is 8250GA00285 in the
    /// stop list, not the station ID (8250GA00286) /nearby gives.
    private static let greenInbound = [
        RouteStop(id: "8250GA00289", name: "Balally", lat: 53.2861, lon: -6.2367, seq: 1, t: 0),
        RouteStop(id: "8250GA00285", name: "Dundrum", lat: 53.2925, lon: -6.2450, seq: 2, t: 120),
        RouteStop(id: "8250GA00284", name: "Milltown", lat: 53.3105, lon: -6.2516, seq: 3, t: 300),
        RouteStop(id: S.stephensGreen.id, name: S.stephensGreen.name, lat: S.stephensGreen.lat, lon: S.stephensGreen.lon, seq: 4, t: 900),
    ]

    private func departure(_ route: String, agency: String, direction: Int, headsign: String?, stop: String, metres: Int) -> NearbyDeparture {
        NearbyDeparture(route: route, agencyId: agency, direction: direction, headsign: headsign, stopId: stop, distanceM: metres,
                        times: [DepartureTime(tripId: "\(route)-1", at: Date().addingTimeInterval(300), delay: 0, source: .live, cancelled: false)])
    }

    private func makeBuilder(_ store: FavouritesStore) async -> JourneyBuilderModel {
        let dundrumStation = DepartureStop(id: S.dundrum.id, name: "Dundrum", lat: S.dundrum.lat, lon: S.dundrum.lon, distanceM: 70)
        let busStop = DepartureStop(id: S.dundrumBus.id, name: "Dundrum Luas", lat: S.dundrumBus.lat, lon: S.dundrumBus.lon, distanceM: 0)
        let farStop = DepartureStop(id: "FAR", name: "Taney Cross", lat: 53.2990, lon: -6.2440, distanceM: 700)
        await nearby.setResponse(NearbyResponse(stops: [dundrumStation], departures: [
            departure("Green", agency: "10000", direction: 1, headsign: "Broombridge", stop: dundrumStation.id, metres: 70),
        ]), for: .luas)
        await nearby.setResponse(NearbyResponse(stops: [busStop, farStop], departures: [
            departure("14", agency: "1", direction: 0, headsign: "Dundrum Luas", stop: busStop.id, metres: 0),
            departure("44", agency: "1", direction: 0, headsign: "Enniskerry", stop: busStop.id, metres: 0),
            departure("11", agency: "1", direction: 1, headsign: "Wadelai Pk", stop: farStop.id, metres: 700),
        ]), for: .bus)
        await nearby.setResponse(.empty, for: .train)
        await stationSource.setStations([Station(id: S.dundrum.id, name: "Dundrum", lat: S.dundrum.lat, lon: S.dundrum.lon)], for: .luas)
        return JourneyBuilderModel(start: start, stopsAfter: [dundrumCastle, dundrumLuasBus], nearby: nearby,
                                   loadStops: { route, direction in route.name == "Green" && direction == 1 ? Self.greenInbound : [] },
                                   stations: StationStore(source: stationSource), store: store)
    }

    func testFiveTapsFromTheFourteenToStStephensGreen() async throws {
        let store = FavouritesStore(defaults: defaults)
        let builder = await makeBuilder(store)
        XCTAssertEqual(builder.step, .getOff)
        XCTAssertEqual(builder.title, "Where do you get off?")
        XCTAssertEqual(builder.stopChoices.map(\.stop.name), ["Dundrum Castle", "Dundrum Luas"])
        await waitUntil { builder.changeStation(near: self.dundrumLuasBus) == .luas }
        XCTAssertEqual(builder.changeStation(near: dundrumCastle), nil, "Dundrum Castle is over 400 m from the Luas")

        // Tap 2: Dundrum Luas. Then take… what leaves within 400 m, all modes.
        await builder.getOff(at: builder.stopChoices[1])
        XCTAssertEqual(builder.step, .thenTake)
        XCTAssertEqual(builder.title, "Then take…")
        XCTAssertEqual(builder.routeChoices.map(\.departure.route), ["44", "Green"],
                       "nearest first; the 14 itself and the 11 (700 m off) are not a change")
        XCTAssertEqual(builder.routeChoices.map(\.metres), [0, 74])

        // Tap 3: the Green towards Broombridge, from the Dundrum stop.
        let green = try XCTUnwrap(builder.routeChoices.first { $0.departure.route == "Green" })
        await builder.take(green)
        XCTAssertEqual(builder.step, .getOff)
        XCTAssertEqual(builder.pending?.destinations, [], "a Luas leg keeps every destination that reaches the stop")
        XCTAssertEqual(builder.stopChoices.map(\.stop.name), ["Milltown", "St. Stephen's Green"],
                       "after Dundrum's platform, found by place")

        // Tap 4: St. Stephen's Green. Tap 5: Save.
        await builder.getOff(at: builder.stopChoices[1])
        XCTAssertEqual(builder.step, .save)
        XCTAssertEqual(builder.name, "To St. Stephen's Green")
        XCTAssertNil(builder.existing)
        XCTAssertTrue(builder.canAddLeg)
        let journey = try XCTUnwrap(builder.save())

        XCTAssertEqual(store.saved.journeys, [journey])
        let way = try XCTUnwrap(journey.ways.first)
        XCTAssertEqual(way.legs.map(\.route.name), ["14", "Green"])
        XCTAssertEqual(way.legs[0].to, S.dundrumBus)
        XCTAssertEqual(way.legs[1].from, S.dundrum)
        XCTAssertEqual(way.legs[1].route, RouteRef(name: "Green", agencyId: "10000"))
        XCTAssertEqual(way.legs[1].direction, 1)
        XCTAssertEqual(way.walks, [180], "75 m: 1:21 at 1.2 m/s with the road factor, a minute more, rounded up")
        XCTAssertNil(way.walkToStart)
        XCTAssertEqual(way.label, "via Dundrum Luas")
    }

    func testAJourneyEndingNearbyTakesTheNewWay() async throws {
        let store = FavouritesStore(defaults: defaults)
        store.save(Journey(id: "J", name: "Town", ways: [S.viaBalally]))
        let builder = await makeBuilder(store)
        await builder.getOff(at: builder.stopChoices[1])
        await builder.take(try XCTUnwrap(builder.routeChoices.first { $0.departure.route == "Green" }))
        await builder.getOff(at: builder.stopChoices[1])

        XCTAssertEqual(builder.existing?.id, "J")
        XCTAssertTrue(builder.addsToExisting, "on by default")
        builder.save()
        XCTAssertEqual(store.saved.journeys.count, 1)
        XCTAssertEqual(store.journey(id: "J")?.ways.map(\.label), ["via Balally Drive", "via Dundrum Luas"])

        let other = await makeBuilder(store)
        await other.getOff(at: other.stopChoices[1])
        await other.take(try XCTUnwrap(other.routeChoices.first { $0.departure.route == "Green" }))
        await other.getOff(at: other.stopChoices[1])
        other.addsToExisting = false
        other.name = "  "
        other.save()
        XCTAssertEqual(store.saved.journeys.map(\.name), ["Town", "To St. Stephen's Green"], "a blank name takes the default")
    }

    func testBackUndoesOneChoiceAtATimeAndAThirdLegIsTheLast() async throws {
        let store = FavouritesStore(defaults: defaults)
        let builder = await makeBuilder(store)
        XCTAssertFalse(builder.canGoBack)
        await builder.getOff(at: builder.stopChoices[1])
        await builder.take(try XCTUnwrap(builder.routeChoices.first { $0.departure.route == "Green" }))
        builder.back()
        XCTAssertEqual(builder.step, .thenTake)
        XCTAssertEqual(builder.routeChoices.count, 2)
        builder.back()
        XCTAssertEqual(builder.step, .getOff)
        XCTAssertEqual(builder.pending?.route.name, "14")
        XCTAssertTrue(builder.legs.isEmpty)
        XCTAssertNil(builder.way)

        await builder.getOff(at: builder.stopChoices[1])
        await builder.take(try XCTUnwrap(builder.routeChoices.first { $0.departure.route == "44" }))
        XCTAssertTrue(builder.stopChoices.isEmpty, "no stops known for the 44 here")
        builder.back()
        await builder.take(try XCTUnwrap(builder.routeChoices.first { $0.departure.route == "Green" }))
        await builder.getOff(at: builder.stopChoices[0]) // Milltown
        XCTAssertEqual(builder.step, .save, "two legs: save, or go on")
        await builder.then()
        XCTAssertEqual(builder.step, .thenTake)
        XCTAssertTrue(builder.routeChoices.isEmpty, "the fake's routes are all 2 km from Milltown")
        builder.back()
        XCTAssertEqual(builder.step, .save)
        XCTAssertEqual(builder.legs.map(\.to.name), ["Dundrum Luas", "Milltown"])
    }

    /// Back while a route's stops load, then another route: the first
    /// one's stops must not land in the second's list.
    func testStopsThatLoadLateDoNotLandInAnotherRoutesList() async throws {
        let store = FavouritesStore(defaults: defaults)
        _ = await makeBuilder(store) // scripts /nearby
        let gate = Gate()
        let builder = JourneyBuilderModel(start: start, stopsAfter: [dundrumLuasBus], nearby: nearby, loadStops: { route, _ in
            if route.name == "44" {
                await gate.wait()
                return [RouteStop(id: S.dundrumBus.id, name: "Dundrum Luas", lat: S.dundrumBus.lat, lon: S.dundrumBus.lon, seq: 1, t: 0),
                        RouteStop(id: "E", name: "Enniskerry", lat: 53.19, lon: -6.17, seq: 2, t: 900)]
            }
            return Self.greenInbound
        }, stations: StationStore(source: stationSource), store: store)
        await builder.getOff(at: builder.stopChoices[0])
        let slow = try XCTUnwrap(builder.routeChoices.first { $0.departure.route == "44" })
        let green = try XCTUnwrap(builder.routeChoices.first { $0.departure.route == "Green" })
        let taking = Task { await builder.take(slow) }
        await waitUntil { builder.pending?.route.name == "44" }
        builder.back()
        XCTAssertFalse(builder.isLoading, "nothing loads on the step gone back to")
        await builder.take(green)
        await gate.open()
        await taking.value
        XCTAssertEqual(builder.pending?.route.name, "Green")
        XCTAssertEqual(builder.stopChoices.map(\.stop.name), ["Milltown", "St. Stephen's Green"])
    }

    func testRoutesThatLoadLateDoNotReplaceAnotherStopsRoutes() async {
        let store = FavouritesStore(defaults: defaults)
        let builder = await makeBuilder(store)
        await nearby.holdNext()
        let gettingOff = Task { await builder.getOff(at: builder.stopChoices[1]) }
        await waitUntil { builder.step == .thenTake }
        builder.back()
        await nearby.release()
        await gettingOff.value
        XCTAssertEqual(builder.step, .getOff)
        XCTAssertTrue(builder.routeChoices.isEmpty)
        XCTAssertFalse(builder.isLoading)
    }

    func testNothingFoundSaysWhatWasSearchedAndAFailedModeIsNotNothing() async {
        XCTAssertEqual(JourneyBuilderModel.nothingFound,
                       "Nothing leaving in the next 90 min: no buses within 300 m, no trams or trains within 400 m.")
        let store = FavouritesStore(defaults: defaults)
        let builder = await makeBuilder(store)
        for mode in TransportMode.allCases { await nearby.setResponse(.empty, for: mode) }
        await nearby.setError(TurasServerError.httpError(statusCode: 502), for: .luas)
        await builder.getOff(at: builder.stopChoices[1])
        XCTAssertNotNil(builder.failure, "the trams were not searched")
    }

    func testEveryModeFailingSaysSo() async {
        let store = FavouritesStore(defaults: defaults)
        let builder = await makeBuilder(store)
        await nearby.setError(TurasServerError.httpError(statusCode: 503))
        await builder.getOff(at: builder.stopChoices[1])
        XCTAssertEqual(builder.step, .thenTake)
        XCTAssertNotNil(builder.failure)
        XCTAssertTrue(builder.routeChoices.isEmpty)
    }

    private actor Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func open() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }

    func testStopsAfterABoardingStopByIdOrNearestPlace() {
        let stops = Self.greenInbound
        XCTAssertEqual(JourneyBuilderModel.stops(stops, after: S.balally).map(\.name), ["Dundrum", "Milltown", "St. Stephen's Green"])
        XCTAssertEqual(JourneyBuilderModel.stops(stops, after: S.stephensGreen), [])
        XCTAssertEqual(JourneyBuilderModel.stops([], after: S.dundrum), [])
    }
}
