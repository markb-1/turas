import CoreLocation
import MapKit
import SwiftUI
import XCTest
@testable import Turas

/// Stops per route and direction, served to StaticDataStore. A hold makes
/// the next stops fetch for a route and direction sleep on the test clock,
/// so a test can act while a load is in flight.
private actor FakeStaticSource: StaticDataSource {
    private let clock: ManualClock?
    private var stops: [String: [RouteStop]] = [:]
    private var routes: [TransportMode: [TransitRoute]] = [:]
    private var holds: [String: Duration] = [:]
    private var error: Error?
    private(set) var stopFetches = 0
    /// Fetches that have reached a hold, readable without awaiting.
    nonisolated var heldCount: Int { heldBox.value }
    private nonisolated let heldBox = AtomicInt()

    init(clock: ManualClock? = nil) {
        self.clock = clock
    }

    func setStops(_ stops: [RouteStop], route: String, direction: Int) {
        self.stops["\(route)|\(direction)"] = stops
    }

    /// Fails every stops fetch.
    func setError(_ error: Error?) { self.error = error }

    func setRoutes(_ routes: [TransportMode: [TransitRoute]]) { self.routes = routes }

    /// Holds the next stops fetch for `route` and `direction` for `delay` of test-clock time.
    func setHold(_ delay: Duration, route: String, direction: Int) {
        holds["\(route)|\(direction)"] = delay
    }

    func fetchRoutes(mode: TransportMode) async throws -> [TransitRoute] { routes[mode] ?? [] }

    func fetchStops(route: String, agency: String?, direction: Int) async throws -> [RouteStop] {
        stopFetches += 1
        if let error { throw error }
        let key = "\(route)|\(direction)"
        if let delay = holds.removeValue(forKey: key), let clock {
            heldBox.value += 1
            await FakeNearbySource.wait(delay, on: clock)
        }
        return stops[key] ?? []
    }
}

@MainActor
final class RouteFocusModelTests: XCTestCase {
    private let clock = ManualClock()
    private let centre = CLLocationCoordinate2D(latitude: 53.3441, longitude: -6.2595)
    private let route39A = RouteRef(name: "39A", agencyId: "1")

    private func stop(_ id: String, _ name: String, lat: Double, lon: Double, seq: Int) -> RouteStop {
        RouteStop(id: id, name: name, lat: lat, lon: lon, seq: seq, t: seq * 60)
    }

    // Outbound runs west along Dame Street; inbound runs back on the other side.
    private lazy var outbound = [
        stop("A", "College Green", lat: 53.3441, lon: -6.2595, seq: 1),
        stop("B", "Dame Street", lat: 53.3439, lon: -6.2660, seq: 2),
        stop("C", "Christchurch", lat: 53.3434, lon: -6.2710, seq: 3),
        stop("FAR", "Ongar", lat: 53.3990, lon: -6.4350, seq: 4),
    ]
    private lazy var inbound = [
        stop("C2", "Christchurch (inbound)", lat: 53.3436, lon: -6.2712, seq: 1),
        stop("B2", "Dame Street (inbound)", lat: 53.3441, lon: -6.2658, seq: 2),
        stop("A2", "College Green (inbound)", lat: 53.3443, lon: -6.2593, seq: 3),
    ]
    private let shape0 = RouteShape(direction: 0, coordinates: [[53.3441, -6.2595], [53.3439, -6.2660], [53.3434, -6.2710], [53.3990, -6.4350]])
    private let shape1 = RouteShape(direction: 1, coordinates: [[53.3436, -6.2712], [53.3443, -6.2593]])

    private func vehicle(_ id: String, route: String, agency: String? = "1", direction: Int, mode: TransportMode = .bus,
                         headsign: String? = nil, trip: String? = nil, at point: (Double, Double) = (53.34, -6.26)) -> Vehicle {
        Vehicle(id: id, tripId: trip ?? "t-\(id)", routeId: route, agencyId: agency, headsign: headsign, direction: direction,
                latitude: point.0, longitude: point.1, bearing: nil, timestamp: clock.now, mode: mode)
    }

    private func arrival(_ id: String, minutes: Int) -> StopArrival {
        StopArrival(id: id, routeId: "39A", headsign: "Ongar", delay: 0,
                    predictedArrival: clock.now.addingTimeInterval(TimeInterval(minutes * 60)), isLive: true, isCancelled: false)
    }

    private func makeModel(
        target: RouteFocusTarget,
        source: FakeFocusSource = FakeFocusSource(),
        staticSource: FakeStaticSource,
        shapes: [String: [RouteShape]],
        userLocation: CLLocationCoordinate2D? = nil,
        openedAt: CLLocationCoordinate2D? = nil
    ) -> RouteFocusModel {
        let store = StaticDataStore(
            source: staticSource,
            bundledStops: RouteStopService(stopsByRoute: [:]),
            cacheDirectory: nil,
            bundledRoutes: { [:] }
        )
        return RouteFocusModel(
            target: target, centre: openedAt ?? centre, userLocation: userLocation, source: source, staticData: store,
            shapes: RouteShapeService(shapes: shapes), clock: clock.appClock, headsignLookup: ["39A_0": "Ongar", "39A_1": "UCD"]
        )
    }

    private func staticSource() async -> FakeStaticSource {
        let source = FakeStaticSource(clock: clock)
        await source.setStops(outbound, route: "39A", direction: 0)
        await source.setStops(inbound, route: "39A", direction: 1)
        return source
    }

    private func target(stop: FocusStop?, direction: Int = 0, headsign: String? = "Ongar") -> RouteFocusTarget {
        RouteFocusTarget(route: route39A, mode: .bus, direction: direction, headsign: headsign, stop: stop)
    }

    func testNowIsTheInjectedClock() async {
        let model = makeModel(target: target(stop: nil), staticSource: await staticSource(), shapes: [:])
        XCTAssertEqual(model.now(), clock.now)
        clock.advance(by: 7)
        XCTAssertEqual(model.now(), clock.now)
    }

    // MARK: - Loading

    func testLoadsStopsShapeAndHighlightsRequestedStop() async {
        let source = FakeFocusSource()
        await source.setVehicles([vehicle("v1", route: "39A", direction: 0), vehicle("v2", route: "39A", direction: 1),
                                  vehicle("v3", route: "46A", direction: 0), vehicle("v4", route: "39A", agency: "2", direction: 0)])
        await source.setArrivals([arrival("a1", minutes: 4)])
        let model = makeModel(target: target(stop: FocusStop(outbound[1])), source: source,
                              staticSource: await staticSource(), shapes: ["39A": [shape0, shape1]],
                              userLocation: centre)
        await model.start()

        XCTAssertEqual(model.stops.map(\.id), ["A", "B", "C", "FAR"])
        XCTAssertEqual(model.shape?.direction, 0)
        XCTAssertEqual(model.highlightedStop?.id, "B", "matched by id against the route's stops")
        XCTAssertEqual(model.highlightedStop?.name, "Dame Street")
        XCTAssertEqual(model.headsign, "Ongar")
        XCTAssertEqual(model.vehicles.map(\.id), ["v1"], "same route, agency and direction only")
        XCTAssertEqual(model.arrivals.map(\.id), ["a1"])
        XCTAssertEqual(model.lastUpdated, clock.now)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.walkingMinutes, GeoUtils.walkingMinutes(metres: 434), "from the user's location")
        let request = await source.lastArrivalRequest
        XCTAssertEqual(request?.stopId, "B")
        XCTAssertEqual(request?.route, route39A)
        XCTAssertEqual(request?.direction, 0)
    }

    func testRequestedStopMissingFromListIsStillUsed() async {
        // The timeline's stop came from the server; the route's stop list may
        // be older bundled data without it. The pin's own stop wins.
        let pin = FocusStop(id: "NEW", name: "New Stop", lat: 53.3440, lon: -6.2600)
        let model = makeModel(target: target(stop: pin), staticSource: await staticSource(), shapes: ["39A": [shape0]])
        await model.start()
        XCTAssertEqual(model.highlightedStop?.id, "NEW")
        XCTAssertEqual(model.highlightedStop?.name, "New Stop")
        XCTAssertEqual(Double(model.distanceFromCentre ?? 0), 35, accuracy: 1)
        XCTAssertNil(model.walkingMinutes, "no user location")
    }

    func testRouteWithoutShapeStillFocuses() async {
        let model = makeModel(target: target(stop: FocusStop(outbound[0])), staticSource: await staticSource(), shapes: [:])
        await model.start()
        XCTAssertNil(model.shape)
        XCTAssertEqual(model.highlightedStop?.id, "A")
        let region = try! XCTUnwrap(model.focusRegion)
        XCTAssertEqual(region.center.latitude, 53.3441, accuracy: 1e-6)
        XCTAssertEqual(region.span.latitudeDelta, 0.008, accuracy: 1e-9)
    }

    func testNoRequestedStopPicksNearestToCentre() async {
        // From a route search result: no stop yet.
        let model = makeModel(target: target(stop: nil), staticSource: await staticSource(), shapes: ["39A": [shape0]])
        await model.start()
        XCTAssertEqual(model.highlightedStop?.id, "A")
    }

    func testHeadsignFallsBackToRouteListThenBundle() async {
        let staticSource = await staticSource()
        await staticSource.setRoutes([.bus: [TransitRoute(name: "39A", agencyId: "1", headsignOutbound: "Ongar (server)", headsignInbound: nil, directions: [0, 1])]])
        let store = StaticDataStore(source: staticSource, bundledStops: RouteStopService(stopsByRoute: [:]), cacheDirectory: nil, bundledRoutes: { [:] })
        await store.refreshRoutesIfStale()
        let model = RouteFocusModel(
            target: target(stop: nil, headsign: nil), centre: centre, userLocation: nil, source: FakeFocusSource(),
            staticData: store, shapes: RouteShapeService(shapes: [:]), clock: clock.appClock, headsignLookup: ["39A_1": "UCD (bundle)"]
        )
        await model.start()
        XCTAssertEqual(model.headsign, "Ongar (server)")
        await model.flipDirection()
        XCTAssertEqual(model.headsign, "UCD (bundle)")
    }

    // MARK: - Flipping

    func testFlipDirectionPicksNearestStopInOtherDirection() async {
        let source = FakeFocusSource()
        let model = makeModel(target: target(stop: FocusStop(outbound[1])), source: source,
                              staticSource: await staticSource(), shapes: ["39A": [shape0, shape1]])
        await model.start()
        XCTAssertEqual(model.highlightedStop?.id, "B")

        await model.flipDirection()
        XCTAssertEqual(model.direction, 1)
        XCTAssertEqual(model.headsign, "UCD", "from the bundled lookup")
        XCTAssertEqual(model.stops.map(\.id), ["C2", "B2", "A2"])
        XCTAssertEqual(model.shape?.direction, 1)
        XCTAssertEqual(model.highlightedStop?.id, "B2", "the stop across the road")
        let request = await source.lastArrivalRequest
        XCTAssertEqual(request?.direction, 1)
        XCTAssertEqual(request?.stopId, "B2")
    }

    func testFlipClearsTheOldDirectionsTimesUntilTheNewOnesArrive() async {
        let source = FakeFocusSource()
        await source.setArrivals([arrival("outbound", minutes: 4)])
        await source.setVehicles([vehicle("v0", route: "39A", direction: 0)])
        let model = makeModel(target: target(stop: FocusStop(outbound[1])), source: source,
                              staticSource: await staticSource(), shapes: ["39A": [shape0, shape1]])
        await model.start()
        XCTAssertEqual(model.arrivals.map(\.id), ["outbound"])

        // The inbound answer fails: "To UCD" must not head the outbound times.
        await source.setError(URLError(.timedOut))
        await model.flipDirection()
        XCTAssertEqual(model.direction, 1)
        XCTAssertEqual(model.arrivals, [])
        XCTAssertEqual(model.vehicles, [])
        XCTAssertNil(model.lastUpdated)
        XCTAssertNotNil(model.errorMessage)
        model.stop()
    }

    /// About 25 routes (118, 77X, 126B, ...) run one way only, half of them
    /// inbound; a search result always asks for outbound.
    func testSearchedOneWayRouteOpensInTheDirectionItRuns() async {
        let staticSource = FakeStaticSource()
        await staticSource.setStops(inbound, route: "39A", direction: 1)
        await staticSource.setRoutes([.bus: [TransitRoute(name: "39A", agencyId: "1", headsignInbound: "UCD", directions: [1])]])
        let source = FakeFocusSource()
        let store = StaticDataStore(source: staticSource, bundledStops: RouteStopService(stopsByRoute: [:]), cacheDirectory: nil, bundledRoutes: { [:] })
        await store.refreshRoutesIfStale()
        let model = RouteFocusModel(
            target: target(stop: nil, headsign: nil), centre: centre, userLocation: nil, source: source,
            staticData: store, shapes: RouteShapeService(shapes: ["39A": [shape1]]), clock: clock.appClock, headsignLookup: [:]
        )
        await model.start()
        XCTAssertEqual(model.direction, 1)
        XCTAssertEqual(model.headsign, "UCD")
        XCTAssertEqual(model.highlightedStop?.id, "A2")
        XCTAssertEqual(model.shape?.direction, 1)
        let request = await source.lastArrivalRequest
        XCTAssertEqual(request?.direction, 1)

        XCTAssertFalse(model.canFlip, "there is no other direction")
        await model.flipDirection()
        XCTAssertEqual(model.direction, 1)
        model.stop()
    }

    func testARowsDirectionIsKeptWhateverTheRouteListSays() async {
        // The row came from the server just now; the cached list may be a week old.
        let staticSource = await staticSource()
        await staticSource.setRoutes([.bus: [TransitRoute(name: "39A", agencyId: "1", directions: [1])]])
        let store = StaticDataStore(source: staticSource, bundledStops: RouteStopService(stopsByRoute: [:]), cacheDirectory: nil, bundledRoutes: { [:] })
        await store.refreshRoutesIfStale()
        let model = RouteFocusModel(
            target: target(stop: FocusStop(outbound[1])), centre: centre, userLocation: nil, source: FakeFocusSource(),
            staticData: store, shapes: RouteShapeService(shapes: [:]), clock: clock.appClock, headsignLookup: [:]
        )
        await model.start()
        XCTAssertEqual(model.direction, 0)
        XCTAssertTrue(model.canFlip, "the list is wrong about this route")
        await model.flipDirection()
        XCTAssertEqual(model.direction, 1)
        XCTAssertTrue(model.canFlip, "the way back to the row's own direction")
        await model.flipDirection()
        XCTAssertEqual(model.direction, 0)
        model.stop()
    }

    // MARK: - Refreshing

    func testTimesStillShowWhenOnlyTheVehiclesFail() async {
        let source = FakeFocusSource()
        await source.setArrivals([arrival("a1", minutes: 4)])
        await source.setVehicleError(TurasServerError.httpError(statusCode: 500))
        let model = makeModel(target: target(stop: nil), source: source, staticSource: await staticSource(), shapes: [:])
        await model.start()
        XCTAssertEqual(model.arrivals.map(\.id), ["a1"])
        XCTAssertEqual(model.lastUpdated, clock.now)
        XCTAssertNil(model.errorMessage)
        model.stop()
    }

    func testOldVehiclesLeaveTheMapWhenTheirFetchesKeepFailing() async {
        let source = FakeFocusSource()
        await source.setArrivals([arrival("a1", minutes: 20)])
        await source.setVehicles([vehicle("v0", route: "39A", direction: 0)])
        let model = makeModel(target: target(stop: nil), source: source, staticSource: await staticSource(), shapes: [:])
        await model.start()
        model.stop()
        await source.setVehicleError(URLError(.timedOut))
        clock.advance(by: 60)
        await model.refresh()
        XCTAssertEqual(model.vehicles.map(\.id), ["v0"], "one missed poll is no reason to blank the map")
        clock.advance(by: 120)
        await model.refresh()
        XCTAssertEqual(model.vehicles, [], "a three minute old position under \"Updated just now\" is wrong")
        XCTAssertEqual(model.arrivals.map(\.id), ["a1"])
    }

    func test429IsSilent() async {
        let source = FakeFocusSource()
        await source.setArrivals([arrival("a1", minutes: 4)])
        let model = makeModel(target: target(stop: nil), source: source, staticSource: await staticSource(), shapes: [:])
        await model.start()
        await source.setError(TurasServerError.httpError(statusCode: 429))
        await model.refresh()
        XCTAssertNil(model.errorMessage, "the next tick retries; the user never sees a rate limit")
        XCTAssertEqual(model.arrivals.map(\.id), ["a1"])
        model.stop()
    }

    func testARateLimitIsSaidWhenThereIsNothingElseToShow() async {
        let source = FakeFocusSource()
        await source.setError(TurasServerError.httpError(statusCode: 429))
        let model = makeModel(target: target(stop: nil), source: source, staticSource: await staticSource(), shapes: [:])
        await model.start()
        XCTAssertEqual(model.emptyState(now: clock.now), .failed("Too many requests. Retrying..."), "not \"Loading times…\" for 30 s")

        await source.setError(nil)
        await source.setArrivals([arrival("a1", minutes: 4)])
        await model.refresh()
        await source.setError(TurasServerError.httpError(statusCode: 429))
        await model.flipDirection()
        XCTAssertEqual(model.emptyState(now: clock.now), .failed("Too many requests. Retrying..."))
        model.stop()
    }

    func testNoUpcomingTimesIsOnlySaidAfterAGoodRefresh() async {
        for error: Error in [URLError(.notConnectedToInternet), TurasServerError.httpError(statusCode: 429)] {
            let source = FakeFocusSource()
            await source.setArrivals([arrival("a1", minutes: 1)])
            let model = makeModel(target: target(stop: nil), source: source, staticSource: await staticSource(), shapes: [:])
            await model.start()
            model.stop()
            clock.advance(by: 120) // a1 has left
            await source.setError(error)
            await model.refresh()
            XCTAssertEqual(model.emptyState(now: clock.now), .failed(ServerErrorText.message(for: error)), "buses may well be coming")

            await source.setError(nil)
            await source.setArrivals([])
            await model.refresh()
            XCTAssertEqual(model.emptyState(now: clock.now), .noTimes)
            clock.advance(by: 3600)
            XCTAssertEqual(model.emptyState(now: clock.now), .loading, "an hour in the background: that answer is no longer news")
        }
    }

    func testTimesDoNotWaitForSlowVehicles() async {
        let source = FakeFocusSource()
        await source.setArrivals([arrival("a1", minutes: 4)])
        await source.setVehicles([vehicle("v0", route: "39A", direction: 0)])
        await source.holdVehicles()
        let model = makeModel(target: target(stop: nil), source: source, staticSource: await staticSource(), shapes: [:])
        let start = Task { await model.start() }
        await waitUntil { source.vehicleFetchCount == 1 && source.arrivalFetchCount == 1 }
        await waitUntil("times shown while the vehicles are out") { model.arrivals.map(\.id) == ["a1"] }
        XCTAssertEqual(model.vehicles, [])
        await source.releaseVehicles()
        await start.value
        XCTAssertEqual(model.vehicles.map(\.id), ["v0"])
        model.stop()
    }

    func testFailedStopsAreAFailureAndAreTriedAgain() async {
        let source = FakeFocusSource()
        await source.setArrivals([arrival("a1", minutes: 4)])
        let staticSource = await staticSource()
        await staticSource.setError(URLError(.notConnectedToInternet))
        // The vehicles answer: the stops' own failure is what counts.
        let model = makeModel(target: target(stop: nil), source: source, staticSource: staticSource, shapes: [:])
        await model.start()
        let offline = "No internet connection. Check your network."
        XCTAssertEqual(model.errorMessage, offline)
        XCTAssertEqual(model.emptyState(now: clock.now), .failed(offline))
        XCTAssertNotEqual(model.stopLine, "No stops found for this route", "nobody answered that")
        XCTAssertNil(model.lastUpdated)
        let fetches = await staticSource.stopFetches
        XCTAssertEqual(fetches, 1, "the first load is not repeated at once")

        await staticSource.setError(nil)
        await model.refresh()
        XCTAssertEqual(model.highlightedStop?.id, "A")
        XCTAssertEqual(model.arrivals.map(\.id), ["a1"])
        XCTAssertNil(model.errorMessage)
        model.stop()
    }

    func testStopsRetriedAfterAFlipAreTheOnesNearTheOldStop() async {
        let staticSource = await staticSource()
        let model = makeModel(target: target(stop: FocusStop(outbound[2])), staticSource: staticSource, shapes: [:])
        await model.start()
        await staticSource.setError(URLError(.timedOut))
        await model.flipDirection()
        XCTAssertNil(model.highlightedStop)
        await staticSource.setError(nil)
        await model.refresh()
        XCTAssertEqual(model.highlightedStop?.id, "C2", "opposite Christchurch, not the map centre")
        model.stop()
    }

    // MARK: - Opened from a row: its destination

    private func train(_ id: String, _ headsign: String?, minutes: Int) -> StopArrival {
        StopArrival(id: id, routeId: "39A", headsign: headsign, delay: 0,
                    predictedArrival: clock.now.addingTimeInterval(TimeInterval(minutes * 60)), isLive: true, isCancelled: false)
    }

    private func listed(_ arrivals: [StopArrival], rowTrips: Set<String>, headsign: String? = "Malahide", stop: FocusStop?) async -> RouteFocusModel {
        let source = FakeFocusSource()
        await source.setArrivals(arrivals)
        var target = target(stop: stop, headsign: headsign)
        target.rowTrips = rowTrips
        let model = makeModel(target: target, source: source, staticSource: await staticSource(), shapes: [:])
        await model.start()
        return model
    }

    func testARowsScreenListsItsDestinationOnly() async {
        let howth = (1...6).map { train("h\($0)", "Howth", minutes: $0) }
        let model = await listed(howth + [train("m1", "Malahide", minutes: 10), train("n", nil, minutes: 12), train("m2", "Malahide", minutes: 25)],
                                 rowTrips: ["m1", "m2"], stop: FocusStop(outbound[1]))
        XCTAssertEqual(model.upcoming(now: clock.now).map(\.id), ["m1", "n", "m2"], "not pushed off the list by six Howth trains")
        await model.flipDirection()
        XCTAssertEqual(model.upcoming(now: clock.now).count, 9, "after a flip the row no longer says which")
        model.stop()
    }

    func testARowsScreenNeverShowsFewerTimesThanTheRow() async {
        // A server that mixes destinations in a row: "Malahide, 2, 14, 27"
        // where the 14 goes to Howth.
        let model = await listed([train("m1", "Malahide", minutes: 2), train("h1", "Howth", minutes: 14), train("h2", "Howth", minutes: 20),
                                  train("m2", "Malahide", minutes: 27)],
                                 rowTrips: ["m1", "h1", "m2"], stop: FocusStop(outbound[1]))
        XCTAssertEqual(model.upcoming(now: clock.now).map(\.id), ["m1", "h1", "m2"], "the row's own times all stay, each with its own destination")
        model.stop()
    }

    func testARowsScreenShowsEverythingWhenNoneOfItsDestinationIsLeft() async {
        let model = await listed([train("m1", "Malahide", minutes: 2), train("h1", "Howth", minutes: 14), train("h2", "Howth", minutes: 20)],
                                 rowTrips: ["m1", "h1"], stop: FocusStop(outbound[1]))
        clock.advance(by: 180) // m1 has left
        XCTAssertEqual(model.upcoming(now: clock.now).map(\.id), ["h1", "h2"])
        model.stop()
    }

    func testSearchAndRowsWithoutADestinationListEverything() async {
        let arrivals = [train("m1", "Malahide", minutes: 2), train("h1", "Howth", minutes: 14)]
        let searched = await listed(arrivals, rowTrips: [], stop: nil)
        XCTAssertEqual(searched.upcoming(now: clock.now).count, 2)
        searched.stop()
        let nameless = await listed(arrivals, rowTrips: ["m1"], headsign: nil, stop: FocusStop(outbound[1]))
        XCTAssertEqual(nameless.upcoming(now: clock.now).count, 2)
        nameless.stop()
    }

    func testARouteThereListsOnlyTheTripsThatGoThere() async {
        let source = FakeFocusSource()
        await source.setArrivals([train("short", "Sandyford", minutes: 2), train("b1", "Brides Glen", minutes: 5),
                                  train("n", nil, minutes: 7), train("p1", "Parnell", minutes: 9), train("s1", "Sandyford", minutes: 12)])
        await source.setVehicles([vehicle("parnell", route: "39A", direction: 0, headsign: "Parnell"),
                                  vehicle("brides", route: "39A", direction: 0, headsign: "Brides Glen"),
                                  vehicle("sandyford", route: "39A", direction: 0, headsign: "Sandyford")])
        var target = target(stop: FocusStop(outbound[1]), headsign: "Brides Glen")
        target.destinations = ["Brides Glen", "Sandyford"]
        let model = makeModel(target: target, source: source, staticSource: await staticSource(), shapes: [:])
        await model.start()
        XCTAssertEqual(model.upcoming(now: clock.now).map(\.id), ["short", "b1", "n", "s1"], "every destination past the place, none short of it")
        XCTAssertEqual(model.mapVehicles(now: clock.now).map(\.id), ["brides", "sandyford"])
        XCTAssertEqual(model.title, "To Brides Glen")
        await model.flipDirection()
        XCTAssertEqual(model.upcoming(now: clock.now).count, 5, "the other way was not asked for")
        model.stop()
    }

    // MARK: - The map

    func testARowsMapShowsItsDestinationsVehiclesOnly() async {
        let source = FakeFocusSource()
        await source.setArrivals([train("m1", "Malahide", minutes: 4), train("h9", "Howth", minutes: 9)])
        await source.setVehicles([
            vehicle("howth", route: "39A", direction: 0, headsign: "Howth"),
            vehicle("malahide", route: "39A", direction: 0, headsign: "Malahide"),
            vehicle("unsaid", route: "39A", direction: 0),
            vehicle("rowTrip", route: "39A", direction: 0, headsign: "Howth", trip: "h9"),
            vehicle("spelt", route: "39A", direction: 0, headsign: "Malahide (Dart)"),
        ])
        var target = target(stop: FocusStop(outbound[1]), headsign: "Malahide")
        target.rowTrips = ["m1", "h9"]
        let model = makeModel(target: target, source: source, staticSource: await staticSource(), shapes: [:])
        await model.start()
        XCTAssertEqual(model.mapVehicles(now: clock.now).map(\.id), ["malahide", "unsaid", "rowTrip", "spelt"],
                       "no Howth train on a Malahide map, unless it is one of the row's times")
        model.stop()
    }

    func testEveryVehicleShowsFromSearchAfterAFlipOrWhenNothingGoesThere() async {
        let source = FakeFocusSource()
        await source.setArrivals([train("h1", "Howth", minutes: 4)])
        await source.setVehicles([vehicle("howth", route: "39A", direction: 0, headsign: "Howth"),
                                  vehicle("howth1", route: "39A", direction: 1, headsign: "Howth")])
        let none = makeModel(target: target(stop: FocusStop(outbound[1]), headsign: "Malahide"), source: source,
                             staticSource: await staticSource(), shapes: [:])
        await none.start()
        XCTAssertEqual(none.mapVehicles(now: clock.now).map(\.id), ["howth"], "the times fell back to every destination, so do the vehicles")
        none.stop()
        let searched = makeModel(target: target(stop: nil, headsign: "Malahide"), source: source, staticSource: await staticSource(), shapes: [:])
        await searched.start()
        XCTAssertEqual(searched.mapVehicles(now: clock.now).map(\.id), ["howth"])
        await searched.flipDirection()
        XCTAssertEqual(searched.mapVehicles(now: clock.now).map(\.id), ["howth1"])
        searched.stop()
    }

    func testLineStopsAreTheRoutesStopsOnTheDrawnLine() async {
        let source = FakeStaticSource(clock: clock)
        let otherBranch = stop("X", "Rathfarnham", lat: 53.2960, lon: -6.2840, seq: 5)
        await source.setStops(outbound + [otherBranch], route: "39A", direction: 0)
        let model = makeModel(target: target(stop: FocusStop(outbound[1])), staticSource: source, shapes: ["39A": [shape0]])
        await model.start()
        XCTAssertEqual(model.lineStops.map(\.id), ["A", "B", "C", "FAR"], "another branch's stop is not on this line")
        model.stop()
        let lineless = makeModel(target: target(stop: FocusStop(outbound[1])), staticSource: source, shapes: [:])
        await lineless.start()
        XCTAssertEqual(lineless.lineStops.count, 5, "with no line to check, every stop")
        lineless.stop()
    }

    func testFocusRegionFramesTheStopTheLineLeadingToItAndTheNextVehicle() throws {
        // A line running east along latitude 53.35, about 670 m per 0.01 degrees.
        let line = RouteShape(direction: 0, coordinates: stride(from: -6.40, through: -6.10, by: 0.005).map { [53.35, $0] })
        let stop = self.stop("S", "Stop", lat: 53.3502, lon: -6.25, seq: 1)
        let alone = RouteFocusModel.focusRegion(stop: stop, shape: line, vehicles: [])
        let west = alone.center.longitude - alone.span.longitudeDelta / 2, east = alone.center.longitude + alone.span.longitudeDelta / 2
        XCTAssertLessThan(west, -6.25 - 0.015, "about 1.2 km of the line leading to the stop")
        XCTAssertGreaterThan(west, -6.25 - 0.04)
        XCTAssertGreaterThan(east, -6.25 + 0.004, "a little beyond it")
        XCTAssertLessThan(east, -6.25 + 0.015)
        XCTAssertGreaterThan(alone.center.latitude, 53.35, "raised to clear the search field")
        XCTAssertLessThan(alone.center.latitude - alone.span.latitudeDelta / 2, 53.3502)

        let next = vehicle("next", route: "39A", direction: 0, at: (53.3501, -6.31)) // 4 km out
        let later = vehicle("later", route: "39A", direction: 0, at: (53.3499, -6.36))
        let passed = vehicle("passed", route: "39A", direction: 0, at: (53.35, -6.20))
        let framed = RouteFocusModel.focusRegion(stop: stop, shape: line, vehicles: [later, passed, next])
        XCTAssertLessThan(framed.center.longitude - framed.span.longitudeDelta / 2, -6.31, "the next one coming takes the camera out to it")
        XCTAssertGreaterThan(framed.center.longitude - framed.span.longitudeDelta / 2, -6.36, "not the one after")
        XCTAssertLessThan(framed.center.longitude + framed.span.longitudeDelta / 2, -6.20, "nor one that has passed")

        let far = vehicle("far", route: "39A", direction: 0, at: (53.35, -6.39)) // 9 km out
        XCTAssertEqual(RouteFocusModel.focusRegion(stop: stop, shape: line, vehicles: [far]).span.longitudeDelta, alone.span.longitudeDelta,
                       accuracy: 1e-9, "too far to be worth zooming out for")
        let offLine = vehicle("off", route: "39A", direction: 0, at: (53.36, -6.30)) // 1 km north of the line
        XCTAssertEqual(RouteFocusModel.focusRegion(stop: stop, shape: line, vehicles: [offLine]).span.longitudeDelta, alone.span.longitudeDelta,
                       accuracy: 1e-9, "on another road")
    }

    func testStopLineWalksOnlyWalkableDistances() async {
        func line(user: CLLocationCoordinate2D?) async -> String {
            let model = makeModel(target: target(stop: FocusStop(outbound[1])), staticSource: await staticSource(), shapes: [:], userLocation: user)
            await model.start()
            defer { model.stop() }
            return model.stopLine
        }
        let near = await line(user: centre)
        XCTAssertEqual(near, "Dame Street · 7 min walk")
        let cork = await line(user: CLLocationCoordinate2D(latitude: 51.8985, longitude: -8.4756))
        XCTAssertTrue(cork.hasSuffix(" km"), "\(cork): nobody walks from Cork")
        let unknown = await line(user: nil)
        XCTAssertEqual(unknown, "Dame Street · 432 m")
    }

    func testTitleFallsBackToTheLastStopNeverADirectionNumber() async {
        func makeNameless(_ staticSource: FakeStaticSource) -> RouteFocusModel {
            let store = StaticDataStore(source: staticSource, bundledStops: RouteStopService(stopsByRoute: [:]), cacheDirectory: nil, bundledRoutes: { [:] })
            return RouteFocusModel(target: target(stop: nil, headsign: nil), centre: centre, userLocation: nil, source: FakeFocusSource(),
                                   staticData: store, shapes: RouteShapeService(shapes: [:]), clock: clock.appClock, headsignLookup: [:])
        }
        let known = makeNameless(await staticSource())
        XCTAssertEqual(known.title, "Loading route…")
        await known.start()
        XCTAssertEqual(known.title, "To Ongar", "the last stop")
        known.stop()
        let unknown = makeNameless(FakeStaticSource())
        await unknown.start()
        XCTAssertEqual(unknown.title, "Destination unknown")
        unknown.stop()
    }

    /// A saved route, a journey's leg or a stop view opens route focus at
    /// the stop itself: without a location, "0 m" from there says nothing.
    func testStopLineHasNoDistanceWhenOpenedAtTheStopItself() async {
        let dame = CLLocationCoordinate2D(latitude: outbound[1].lat, longitude: outbound[1].lon)
        let model = makeModel(target: target(stop: FocusStop(outbound[1])), staticSource: await staticSource(), shapes: [:], openedAt: dame)
        await model.start()
        XCTAssertEqual(model.stopLine, "Dame Street")
        model.stop()
        let located = makeModel(target: target(stop: FocusStop(outbound[1])), staticSource: await staticSource(), shapes: [:],
                                userLocation: centre, openedAt: dame)
        await located.start()
        XCTAssertEqual(located.stopLine, "Dame Street · 7 min walk", "the user's own distance still shows")
        located.stop()
    }

    func testStopLineSaysSoWhenTheRouteHasNoStops() async {
        let model = makeModel(target: target(stop: nil), staticSource: FakeStaticSource(), shapes: [:])
        XCTAssertEqual(model.stopLine, "Finding a stop…")
        await model.start()
        XCTAssertEqual(model.stopLine, "No stops found for this route")
        XCTAssertNil(model.errorMessage, "the server answered")
        XCTAssertEqual(model.emptyState(now: clock.now), .noStops, "\"at this stop\" means nothing without one")
        model.stop()
    }

    func testRefreshesEvery30SecondsAndStopsOnStop() async {
        let source = FakeFocusSource()
        let model = makeModel(target: target(stop: nil), source: source, staticSource: await staticSource(), shapes: [:])
        await model.start()
        await waitUntil { self.clock.sleeperCount == 1 }
        XCTAssertEqual(source.arrivalFetchCount, 1)

        clock.advance(by: 30)
        await waitUntil { source.arrivalFetchCount == 2 }
        await waitUntil { self.clock.sleeperCount == 1 }

        model.scenePhaseChanged(to: .background)
        await waitUntil { self.clock.sleeperCount == 0 }
        clock.advance(by: 60)
        XCTAssertEqual(source.arrivalFetchCount, 2)

        model.scenePhaseChanged(to: .active)
        await waitUntil { source.arrivalFetchCount == 3 }

        model.stop()
        await waitUntil { self.clock.sleeperCount == 0 }
    }

    func testErrorKeepsLastArrivalsAndVehicles() async {
        let source = FakeFocusSource()
        await source.setArrivals([arrival("a1", minutes: 4)])
        await source.setVehicles([vehicle("v1", route: "39A", direction: 0)])
        let model = makeModel(target: target(stop: nil), source: source, staticSource: await staticSource(), shapes: [:])
        await model.start()
        XCTAssertNil(model.errorMessage)

        await source.setError(URLError(.notConnectedToInternet))
        await model.refresh()
        XCTAssertEqual(model.arrivals.map(\.id), ["a1"])
        XCTAssertEqual(model.vehicles.map(\.id), ["v1"])
        XCTAssertEqual(model.errorMessage, "No internet connection. Check your network.")

        await source.setError(nil)
        await model.refresh()
        XCTAssertNil(model.errorMessage)
    }

    func testLuasUsesLuasArrivalsAndHasNoVehicles() async {
        let source = FakeFocusSource()
        await source.setLuasArrivals([arrival("l1", minutes: 3)])
        await source.setVehicles([vehicle("tram", route: "Green", agency: "10000", direction: 0, mode: .luas)])
        let staticSource = FakeStaticSource()
        await staticSource.setStops([stop("ABB", "Abbey Street", lat: 53.3485, lon: -6.2583, seq: 1)], route: "Green", direction: 0)
        let target = RouteFocusTarget(route: RouteRef(name: "Green", agencyId: "10000"), mode: .luas, direction: 0, headsign: "Brides Glen", stop: nil)
        let model = makeModel(target: target, source: source, staticSource: staticSource, shapes: [:])
        await model.start()

        XCTAssertEqual(model.arrivals.map(\.id), ["l1"])
        XCTAssertEqual(model.vehicles, [], "the Luas has no live positions")
        let vehicleFetches = await source.vehicleFetches
        XCTAssertEqual(vehicleFetches, 0, "and the app does not ask")
        let luasFetches = await source.luasFetches
        XCTAssertEqual(luasFetches, 1)
        let arrivalFetches = await source.arrivalFetches
        XCTAssertEqual(arrivalFetches, 0)
    }

    func testFlipBackRestoresTheTargetHeadsign() async {
        let model = makeModel(target: target(stop: FocusStop(outbound[1]), headsign: "Ongar (row)"),
                              staticSource: await staticSource(), shapes: ["39A": [shape0, shape1]])
        await model.start()
        XCTAssertEqual(model.headsign, "Ongar (row)")
        await model.flipDirection()
        XCTAssertEqual(model.headsign, "UCD", "from the bundled lookup")
        await model.flipDirection()
        XCTAssertEqual(model.direction, 0)
        XCTAssertEqual(model.headsign, "Ongar (row)", "the row's headsign, not the lookup's")
        model.stop()
    }

    func testRefreshDuringFlipLoadDoesNotFetchWithTheOldStop() async {
        let source = FakeFocusSource()
        let staticSource = await staticSource()
        let model = makeModel(target: target(stop: FocusStop(outbound[1])), source: source,
                              staticSource: staticSource, shapes: ["39A": [shape0, shape1]])
        await model.start()
        await waitUntil { self.clock.sleeperCount == 1 }
        XCTAssertEqual(source.arrivalFetchCount, 1)

        await staticSource.setHold(.seconds(5), route: "39A", direction: 1)
        let flip = Task { await model.flipDirection() }
        await waitUntil("the inbound stops fetch is held") { staticSource.heldCount == 1 }
        // Only the held fetch sleeps: the flip cancelled the 30 s loop first.
        await waitUntil("the loop's sleeper is gone") { self.clock.sleeperCount == 1 }
        XCTAssertTrue(model.isLoading)
        XCTAssertEqual(model.direction, 1)
        XCTAssertEqual(model.highlightedStop?.id, "B", "still the outbound stop mid-load")

        // A tick or an immediate resume landing mid-load must not ask for
        // the outbound stop's arrivals in the inbound direction.
        await model.refresh()
        XCTAssertEqual(source.arrivalFetchCount, 1)

        clock.advance(by: 5)
        await flip.value
        XCTAssertEqual(source.arrivalFetchCount, 2)
        let request = await source.lastArrivalRequest
        XCTAssertEqual(request?.stopId, "B2")
        XCTAssertEqual(request?.direction, 1)
        model.stop()
    }

    func testForegroundAfterStopDoesNotRestartRefreshing() async {
        let source = FakeFocusSource()
        let model = makeModel(target: target(stop: nil), source: source, staticSource: await staticSource(), shapes: [:])
        await model.start()
        await waitUntil { self.clock.sleeperCount == 1 }
        XCTAssertEqual(source.arrivalFetchCount, 1)

        model.stop()
        await waitUntil { self.clock.sleeperCount == 0 }
        model.scenePhaseChanged(to: .background)
        model.scenePhaseChanged(to: .active)
        // Absence check: let a wrongly restarted loop run its immediate
        // refresh (main-actor turns and actor hops; no clock time passes).
        for _ in 0..<50 {
            await Task.yield()
            _ = await source.vehicleFetches
        }
        XCTAssertEqual(source.arrivalFetchCount, 1, "a closed focus stays closed")
        XCTAssertEqual(clock.sleeperCount, 0)
    }

    func testStartAfterStopDoesNothing() async {
        // Focus closed or replaced before its start task ran.
        let source = FakeFocusSource()
        let model = makeModel(target: target(stop: nil), source: source, staticSource: await staticSource(), shapes: [:])
        model.stop()
        await model.start()
        XCTAssertEqual(source.arrivalFetchCount, 0, "a stopped focus never fetches")
        XCTAssertEqual(clock.sleeperCount, 0, "and never polls")
    }

    // MARK: - Pure helpers

    func testPickStop() {
        let point = CLLocationCoordinate2D(latitude: 53.3439, longitude: -6.2661)
        XCTAssertEqual(RouteFocusModel.pickStop(requested: FocusStop(outbound[2]), in: outbound, nearestTo: point)?.id, "C", "id match first")
        let unknown = FocusStop(id: "X", name: "X", lat: 53.3439, lon: -6.2661)
        XCTAssertEqual(RouteFocusModel.pickStop(requested: unknown, in: outbound, nearestTo: point)?.id, "X", "a requested stop not in the list is used as is")
        XCTAssertEqual(RouteFocusModel.pickStop(requested: nil, in: outbound, nearestTo: point)?.id, "B", "nearest to the point")
        XCTAssertNil(RouteFocusModel.pickStop(requested: nil, in: [], nearestTo: point))
    }

    /// Both branches pass the stop: the line drawn goes where the header says.
    func testDrawsTheBranchTheHeaderNames() async {
        let source = await staticSource()
        let saggart = RouteShape(direction: 0, to: ["Saggart"], coordinates: [[53.3441, -6.2595], [53.2847, -6.4378]])
        let tallaght = RouteShape(direction: 0, to: ["Tallaght"], coordinates: [[53.3441, -6.2595], [53.2875, -6.3746]])
        for (headsign, expected) in [("LUAS Tallaght", tallaght), ("Saggart", saggart), ("Red Cow", saggart)] {
            let target = RouteFocusTarget(route: route39A, mode: .bus, direction: 0, headsign: headsign, stop: FocusStop(outbound[0]))
            let model = makeModel(target: target, staticSource: source, shapes: ["39A": [saggart, tallaght]])
            await model.start()
            XCTAssertEqual(model.shape?.coordinates, expected.coordinates, headsign)
            model.stop()
        }
    }

    func testFocusRegionWithoutALineIsTheStop() {
        let alone = RouteFocusModel.focusRegion(stop: outbound[1], shape: nil, vehicles: [])
        XCTAssertEqual(alone.center.latitude, outbound[1].lat, accuracy: 1e-9)
        XCTAssertEqual(alone.span.latitudeDelta, 0.008, accuracy: 1e-9)
    }
}
