import CoreLocation
import SwiftUI
import XCTest
@testable import Turas

@MainActor
final class SavedModelTests: XCTestCase {
    private let clock = ManualClock()
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "SavedModelTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private let collegeGreen = SavedStop(StopTarget(SampleData.collegeGreen, mode: .bus))
    private let abbeyStreet = SavedStop(StopTarget(SampleData.abbeyStreet, mode: .luas))

    private func route(_ name: String = "39A", mode: TransportMode = .bus, destinations: [String] = ["Ongar"]) -> SavedRouteStop {
        SavedRouteStop(route: RouteRef(name: name, agencyId: "1"), mode: mode, direction: 0, headsign: destinations.first ?? "Ongar",
                       stop: SavedPlace(id: "8220DB000400", name: "College Green", lat: 53.3441, lon: -6.2595), destinations: destinations)
    }

    private func arrival(_ id: String, minutes: Int, headsign: String? = "Ongar", source: DepartureSource = .live, cancelled: Bool = false) -> StopArrival {
        StopArrival(id: id, routeId: "39A", headsign: headsign, delay: 0, predictedArrival: clock.now.addingTimeInterval(TimeInterval(minutes * 60)),
                    isLive: source == .live, isCancelled: cancelled, reportedSource: source)
    }

    private func makeModel(_ store: FavouritesStore, stops: FakeStopSource = FakeStopSource(), routes: FakeFocusSource = FakeFocusSource()) -> SavedModel {
        SavedModel(store: store, stops: stops, routes: routes, clock: clock.appClock)
    }

    private func drain(_ source: FakeStopSource) async {
        for _ in 0..<50 {
            await Task.yield()
            _ = await source.stopIds
        }
    }

    func testShowFetchesEveryItemThenEvery30SecondsUntilHidden() async {
        let store = FavouritesStore(defaults: defaults)
        store.save(collegeGreen)
        store.save(abbeyStreet)
        store.save(route())
        let stops = FakeStopSource(), routes = FakeFocusSource()
        await routes.setArrivals([arrival("a", minutes: 3), arrival("b", minutes: 21, source: .realtime)])
        let model = makeModel(store, stops: stops, routes: routes)
        XCTAssertEqual(stops.callCount, 0, "nothing until the tab shows")

        model.show()
        await waitUntil { model.lastUpdated != nil }
        await waitUntil { self.clock.sleeperCount == 1 }
        let asked = await stops.stopIds
        XCTAssertEqual(Set(asked), ["8220DB000400", "LUAS-ABB"])
        XCTAssertEqual(routes.arrivalFetchCount, 1)
        XCTAssertEqual(model.status, .loaded)
        XCTAssertEqual(model.board(for: collegeGreen)?.info?.code, "400")
        XCTAssertEqual(model.board(for: abbeyStreet)?.departures.count, 2)
        XCTAssertEqual(model.arrivals(for: route()).map(\.id), ["a", "b"])

        clock.advance(by: 30)
        await waitUntil { stops.callCount == 4 }
        await waitUntil { self.clock.sleeperCount == 1 }

        model.hide()
        await waitUntil("the loop ends when the tab goes") { self.clock.sleeperCount == 0 }
        clock.advance(by: 60)
        await drain(stops)
        XCTAssertEqual(stops.callCount, 4)
        XCTAssertEqual(routes.arrivalFetchCount, 2)
    }

    func testBackgroundPausesAndForegroundFetchesAtOnce() async {
        let store = FavouritesStore(defaults: defaults)
        store.save(collegeGreen)
        let stops = FakeStopSource()
        let model = makeModel(store, stops: stops)
        model.show()
        await waitUntil { stops.callCount == 1 }
        await waitUntil { self.clock.sleeperCount == 1 }

        model.scenePhaseChanged(to: .background)
        await waitUntil { self.clock.sleeperCount == 0 }
        model.scenePhaseChanged(to: .active)
        await waitUntil("back in the foreground: a fetch now") { stops.callCount == 2 }

        model.hide()
        model.scenePhaseChanged(to: .background)
        model.scenePhaseChanged(to: .active)
        await drain(stops)
        XCTAssertEqual(stops.callCount, 2, "a hidden tab does not fetch on return")
    }

    func testNothingSavedFetchesNothing() async {
        let stops = FakeStopSource(), routes = FakeFocusSource()
        let model = makeModel(FavouritesStore(defaults: defaults), stops: stops, routes: routes)
        model.show()
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain(stops)
        XCTAssertEqual(stops.callCount, 0)
        XCTAssertEqual(routes.arrivalFetchCount, 0)
        model.hide()
    }

    func testANewlySavedItemIsFetchedWhileShown() async {
        let store = FavouritesStore(defaults: defaults)
        store.save(collegeGreen)
        let stops = FakeStopSource()
        let model = makeModel(store, stops: stops)
        model.show()
        await waitUntil { stops.callCount == 1 }
        await waitUntil { self.clock.sleeperCount == 1 }

        store.save(abbeyStreet)
        await waitUntil("only the new stop is asked for") { stops.callCount == 2 }
        let asked = await stops.stopIds
        XCTAssertEqual(asked.last, "LUAS-ABB")
        await waitUntil { model.board(for: self.abbeyStreet) != nil }

        store.moveStops(from: IndexSet(integer: 1), to: 0)
        await drain(stops)
        XCTAssertEqual(stops.callCount, 2, "reordering fetches nothing")
        model.hide()
    }

    func testLuasRoutesAskTheLuasForecast() async {
        let store = FavouritesStore(defaults: defaults)
        store.save(route("Green", mode: .luas, destinations: ["Brides Glen"]))
        let routes = FakeFocusSource()
        let model = makeModel(store, routes: routes)
        model.show()
        await waitUntil { routes.luasFetchCount == 1 }
        XCTAssertEqual(routes.arrivalFetchCount, 0)
        let request = await routes.lastArrivalRequest
        XCTAssertEqual(request?.stopId, "8220DB000400")
        XCTAssertEqual(request?.route.name, "Green")
        model.hide()
    }

    func testFailureKeepsTheLastAnswerAndRetryFetches() async {
        let store = FavouritesStore(defaults: defaults)
        store.save(collegeGreen)
        let stops = FakeStopSource()
        let model = makeModel(store, stops: stops)
        model.show()
        await waitUntil { model.status == .loaded }
        let updated = model.lastUpdated

        await stops.setError(URLError(.notConnectedToInternet))
        await waitUntil { self.clock.sleeperCount == 1 }
        clock.advance(by: 30)
        await waitUntil { if case .failed = model.status { return true } else { return false } }
        XCTAssertEqual(model.board(for: collegeGreen)?.departures.count, 2, "the last rows stay")
        XCTAssertEqual(model.lastUpdated, updated, "and say how old they are")

        await stops.setError(nil)
        model.retry()
        await waitUntil { model.status == .loaded }
        XCTAssertGreaterThan(model.lastUpdated ?? .distantPast, updated ?? .distantFuture)
        model.hide()
    }

    func testStartingUpAndRateLimit() async {
        let store = FavouritesStore(defaults: defaults)
        store.save(collegeGreen)
        let stops = FakeStopSource()
        await stops.setError(TurasServerError.httpError(statusCode: 503))
        let model = makeModel(store, stops: stops)
        model.show()
        await waitUntil { model.status == .starting }

        await stops.setError(TurasServerError.httpError(statusCode: 429))
        await waitUntil { self.clock.sleeperCount == 1 }
        clock.advance(by: 30)
        await waitUntil { stops.callCount == 2 }
        await drain(stops)
        XCTAssertEqual(model.status, .starting, "a rate limit says nothing; the next tick retries")
        model.hide()
    }

    func testAStopThatLeftTheTimetableIsGoneAndNotAskedAgain() async {
        let store = FavouritesStore(defaults: defaults)
        store.save(collegeGreen)
        let stops = FakeStopSource()
        await stops.setResponse(nil, for: collegeGreen.stop.id)
        let model = makeModel(store, stops: stops)
        model.show()
        await waitUntil { model.board(for: self.collegeGreen)?.isGone == true }
        XCTAssertEqual(model.status, .loaded, "one gone stop is not a failure")
        await waitUntil { self.clock.sleeperCount == 1 }
        clock.advance(by: 30)
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain(stops)
        XCTAssertEqual(stops.callCount, 1)
        model.hide()
    }

    func testAtMostFourRequestsAtOnce() async {
        let store = FavouritesStore(defaults: defaults)
        let ids = (0..<6).map { "S\($0)" }
        let stops = FakeStopSource()
        for id in ids {
            store.save(SavedStop(StopTarget(id: id, name: id, lat: 53.34, lon: -6.26, mode: .bus)))
            await stops.hold(id)
        }
        let model = makeModel(store, stops: stops)
        model.show()
        await waitUntil { stops.callCount == 4 }
        await drain(stops)
        XCTAssertEqual(stops.callCount, 4, "four in flight, the rest wait")

        let first = await stops.stopIds[0]
        await stops.release(first)
        await waitUntil("one ends, the next starts") { stops.callCount == 5 }
        for id in ids { await stops.release(id) }
        await waitUntil { stops.callCount == 6 }
        model.hide()
    }

    func testShowWithinTenSecondsOfARefreshFetchesOnlyWhatIsMissing() async {
        let store = FavouritesStore(defaults: defaults)
        store.save(collegeGreen)
        let stops = FakeStopSource()
        let model = makeModel(store, stops: stops)
        model.show()
        await waitUntil { stops.callCount == 1 }
        await waitUntil { self.clock.sleeperCount == 1 }
        model.hide()
        await waitUntil { self.clock.sleeperCount == 0 }

        clock.advance(by: 5)
        store.save(abbeyStreet) // starred elsewhere: not fetched while hidden
        model.show()
        await waitUntil { stops.callCount == 2 }
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain(stops)
        let asked = await stops.stopIds
        XCTAssertEqual(asked, ["8220DB000400", "LUAS-ABB"], "back within 10 s: only the new stop")

        clock.advance(by: 24)
        await drain(stops)
        XCTAssertEqual(stops.callCount, 2)
        clock.advance(by: 1)
        await waitUntil("the next refresh is 30 s after the last") { stops.callCount == 4 }
        await waitUntil { self.clock.sleeperCount == 1 }

        model.hide()
        await waitUntil { self.clock.sleeperCount == 0 }
        clock.advance(by: 10)
        model.show()
        await waitUntil("10 s on, showing refreshes everything") { stops.callCount == 6 }
        model.hide()
    }

    func testOneFailingStopDoesNotMarkTheTabStaleAndItsTimesGoAfterTwoMinutes() async {
        let store = FavouritesStore(defaults: defaults)
        let dameStreet = SavedStop(StopTarget(SampleData.dameStreet, mode: .bus))
        store.save(collegeGreen)
        store.save(dameStreet)
        let stops = FakeStopSource()
        let model = makeModel(store, stops: stops)
        model.show()
        await waitUntil { model.status == .loaded }
        await waitUntil { self.clock.sleeperCount == 1 }
        XCTAssertFalse(model.isStale(dameStreet, now: clock.now))

        await stops.setError(URLError(.badServerResponse), for: dameStreet.stop.id)
        for tick in 1...5 {
            clock.advance(by: 30)
            await waitUntil { stops.callCount == 2 + 2 * tick }
            await waitUntil { self.clock.sleeperCount == 1 }
            await drain(stops)
            XCTAssertEqual(model.status, .loaded, "one failing stop is not the tab failing")
            XCTAssertEqual(model.lastUpdated, clock.now)
            XCTAssertFalse(model.isStale(collegeGreen, now: clock.now))
            if tick == 4 {
                XCTAssertFalse(model.isStale(dameStreet, now: clock.now), "2 minutes old is still shown")
            }
        }
        XCTAssertTrue(model.isStale(dameStreet, now: clock.now), "older than 2 minutes: its times go")
        XCTAssertEqual(model.board(for: dameStreet)?.departures.count, 1, "kept, for when it answers again")
        model.hide()
    }

    func testARouteWithoutAFreshAnswerGoesStale() async {
        let store = FavouritesStore(defaults: defaults)
        store.save(route())
        let routes = FakeFocusSource()
        let model = makeModel(store, routes: routes)
        XCTAssertFalse(model.isStale(route(), now: clock.now), "never answered is loading, not stale")
        model.show()
        await waitUntil { model.hasAnswer(for: self.route()) }
        await waitUntil { self.clock.sleeperCount == 1 }
        await routes.setError(URLError(.timedOut))
        clock.advance(by: 121)
        await waitUntil { routes.arrivalFetchCount == 2 }
        await waitUntil { if case .failed = model.status { return true } else { return false } }
        XCTAssertTrue(model.isStale(route(), now: clock.now))
        model.hide()
    }

    func testDistanceFromTheUser() {
        let model = makeModel(FavouritesStore(defaults: defaults))
        XCTAssertNil(model.distanceMetres(to: collegeGreen.stop))
        model.userLocation = CLLocationCoordinate2D(latitude: 53.3441, longitude: -6.2595)
        XCTAssertEqual(model.distanceMetres(to: collegeGreen.stop), 0)
    }

    // MARK: - Rows

    func testRouteRowNarrowsToTheSavedDestinations() {
        let arrivals = [arrival("a", minutes: 2, headsign: "Sandyford"), arrival("b", minutes: 4, headsign: "Brides Glen"),
                        arrival("c", minutes: 6, headsign: nil), arrival("d", minutes: 9, headsign: "Brides Glen"),
                        arrival("e", minutes: 12, headsign: "Brides Glen")]
        let saved = route("Green", mode: .luas, destinations: ["Brides Glen"])
        let row = saved.departure(from: arrivals, distanceMetres: 240)
        XCTAssertEqual(row.times.map(\.tripId), ["b", "c", "d"], "the saved run, three times")
        XCTAssertEqual(row.headsign, "Brides Glen")
        XCTAssertEqual(row.distanceM, 240)
        XCTAssertEqual(row.route, "Green")

        let all = route("Green", mode: .luas, destinations: [])
        XCTAssertEqual(all.departure(from: arrivals, distanceMetres: nil).times.map(\.tripId), ["a", "b", "c"], "no destinations: every trip")
        XCTAssertEqual(route(destinations: ["Nowhere"]).narrowed(arrivals).map(\.id), ["c"], "one not saying counts, as in route focus")
        let named = arrivals.filter { $0.headsign != nil }
        XCTAssertEqual(route(destinations: ["Nowhere"]).narrowed(named).count, 4, "none matches: all of them")
    }

    func testRouteRowKeepsSourceDelayAndCancellation() {
        let late = StopArrival(id: "x", routeId: "39A", headsign: "Ongar", delay: 240, predictedArrival: clock.now.addingTimeInterval(300),
                               isLive: false, isCancelled: true, reportedSource: .realtime)
        let time = route().departure(from: [late], distanceMetres: nil).times[0]
        XCTAssertEqual(time.source, .realtime)
        XCTAssertEqual(time.delay, 240)
        XCTAssertTrue(time.cancelled)
    }

    func testSavedRouteOpensFocusNarrowedAsSaved() {
        let narrowed = route("14", destinations: ["Dundrum Luas"]).target
        XCTAssertEqual(narrowed.narrowedTo, ["Dundrum Luas"])
        XCTAssertEqual(narrowed.stop?.id, "8220DB000400")
        let all = route("14", destinations: []).target
        XCTAssertEqual(all.headsign, "Ongar")
        XCTAssertEqual(all.narrowedTo, [], "saved listing every trip: the headsign does not narrow it")
    }
}
