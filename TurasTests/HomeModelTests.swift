import Combine
import CoreLocation
import MapKit
import SwiftUI
import XCTest
@testable import Turas

@MainActor
private final class FakeLocation: LocationProviding {
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published var userLocation: CLLocationCoordinate2D?
    /// What the user answers when the prompt is shown.
    var answer: CLAuthorizationStatus = .authorizedWhenInUse
    var fix: CLLocationCoordinate2D? = CLLocationCoordinate2D(latitude: 53.3441, longitude: -6.2595)
    private(set) var requests = 0
    /// While true, `requestLocation` waits for `release()`.
    var isHeld = false
    private var waiting: CheckedContinuation<Void, Never>?

    func release() {
        isHeld = false
        waiting?.resume()
        waiting = nil
    }

    var authorizationStatusPublisher: AnyPublisher<CLAuthorizationStatus, Never> {
        $authorizationStatus.eraseToAnyPublisher()
    }

    var userLocationPublisher: AnyPublisher<CLLocationCoordinate2D?, Never> {
        $userLocation.eraseToAnyPublisher()
    }

    func requestLocation() async -> CLLocationCoordinate2D? {
        requests += 1
        if authorizationStatus == .notDetermined {
            authorizationStatus = answer
        }
        guard authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways else { return nil }
        if isHeld {
            await withCheckedContinuation { waiting = $0 }
        }
        if let fix { userLocation = fix }
        return fix
    }
}

private actor EmptyStaticSource: StaticDataSource {
    func fetchRoutes(mode: TransportMode) async throws -> [TransitRoute] { [] }
    func fetchStops(route: String, agency: String?, direction: Int) async throws -> [RouteStop] { [] }
}

/// Serves 39A's stops, with an error or a hold first.
private actor StopsSource: StaticDataSource {
    static let stop = RouteStop(id: "FAR", name: "Ongar", lat: 53.3990, lon: -6.4350, seq: 1, t: 0)
    private var error: Error?
    private var isHeld = false
    private var waiting: CheckedContinuation<Void, Never>?
    nonisolated let fetches = AtomicInt()

    func setError(_ error: Error?) { self.error = error }
    func hold() { isHeld = true }
    func release() {
        isHeld = false
        waiting?.resume()
        waiting = nil
    }

    func fetchRoutes(mode: TransportMode) async throws -> [TransitRoute] { [] }
    func fetchStops(route: String, agency: String?, direction: Int) async throws -> [RouteStop] {
        fetches.value += 1
        if isHeld { await withCheckedContinuation { waiting = $0 } }
        if let error { throw error }
        return [Self.stop]
    }
}

/// Serves College Green and Ongar for any route and direction, so a flip
/// lands back on College Green.
private actor CollegeGreenStopsSource: StaticDataSource {
    func fetchRoutes(mode: TransportMode) async throws -> [TransitRoute] { [] }
    func fetchStops(route: String, agency: String?, direction: Int) async throws -> [RouteStop] {
        let green = SampleData.collegeGreen
        return [RouteStop(id: green.id, name: green.name, lat: green.lat, lon: green.lon, seq: 1, t: 0), StopsSource.stop]
    }
}

private actor NoPlaces: PlaceSearching {
    func searchPlaces(_ query: String) async throws -> [PlaceResult] { [] }
}

@MainActor
final class HomeModelTests: XCTestCase {
    private let clock = ManualClock()
    private let nearbySource = FakeNearbySource()
    private let focusSource = FakeFocusSource()
    private let stopSource = FakeStopSource()
    private let stationSource = FakeStationSource()
    private let location = FakeLocation()
    private let collegeGreen = CLLocationCoordinate2D(latitude: 53.3441, longitude: -6.2595)
    private let collegeGreenStop = StopTarget(SampleData.collegeGreen, mode: .bus)
    private let dameStreetStop = StopTarget(SampleData.dameStreet, mode: .bus)
    /// The user location each route focus was made with.
    private var focusUserLocations: [CLLocationCoordinate2D?] = []
    /// What VoiceOver was told, and whether it is running.
    private var announcements: [String] = []
    private var voiceOverRunning = false
    private let defaultsSuite = "HomeModelTests-\(UUID().uuidString)"
    /// Saved items and the last tab, in a suite of the test's own.
    private lazy var favourites = FavouritesStore(defaults: UserDefaults(suiteName: defaultsSuite)!)

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: defaultsSuite)
        super.tearDown()
    }

    private func makeModel(refreshRoutes: HomeModel.RouteRefresh? = nil, staticSource: StaticDataSource = EmptyStaticSource(),
                           shapes: [String: [RouteShape]] = [:]) -> HomeModel {
        let nearby = NearbyModel(source: nearbySource, clock: clock.appClock)
        let search = SearchModel(source: FakeSearchSource(), places: NoPlaces(), clock: clock.appClock)
        let stations = StationStore(source: stationSource)
        let saved = SavedModel(store: favourites, stops: stopSource, routes: focusSource, rides: FakeRideSource(), clock: clock.appClock)
        let store = StaticDataStore(source: staticSource, bundledStops: RouteStopService(stopsByRoute: [:]), cacheDirectory: nil, bundledRoutes: { [:] })
        let clock = clock
        let focusSource = focusSource
        let stopSource = stopSource
        return HomeModel(nearby: nearby, search: search, stations: stations, saved: saved, location: location, clock: clock.appClock,
                         announce: { [weak self] in self?.announcements.append($0) },
                         isVoiceOverRunning: { [weak self] in self?.voiceOverRunning ?? false },
                         refreshRoutes: refreshRoutes, makeFocus: { [weak self] target, centre, userLocation in
            self?.focusUserLocations.append(userLocation)
            return RouteFocusModel(target: target, centre: centre, userLocation: userLocation, source: focusSource,
                                   staticData: store, shapes: RouteShapeService(shapes: shapes), clock: clock.appClock, headsignLookup: [:])
        }, makeStop: { target, userLocation in
            StopModel(target: target, userLocation: userLocation, source: stopSource, clock: clock.appClock)
        }, makeJourney: { journey in
            JourneyModel(journey: journey, shapes: RouteShapeService(shapes: shapes), source: focusSource, clock: clock.appClock)
        }, makeBuilder: { [favourites, nearbySource] start, stopsAfter in
            JourneyBuilderModel(start: start, stopsAfter: stopsAfter, nearby: nearbySource,
                                loadStops: { route, direction in await store.stops(for: route, direction: direction) },
                                stations: stations, store: favourites)
        })
    }

    private func centre(of position: MapCameraPosition) -> CLLocationCoordinate2D? {
        position.region?.center
    }

    private func assertCentre(_ position: MapCameraPosition, is expected: CLLocationCoordinate2D, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let actual = centre(of: position)
        XCTAssertEqual(actual?.latitude ?? 0, expected.latitude, accuracy: 1e-6, message, file: file, line: line)
        XCTAssertEqual(actual?.longitude ?? 0, expected.longitude, accuracy: 1e-6, message, file: file, line: line)
    }

    /// Loads the timeline as the map view would: settle, fire the timer.
    private func loadTimeline(_ model: HomeModel) async {
        model.mapCameraSettled(centre: collegeGreen)
        await waitUntil { self.clock.sleeperCount == 1 }
        clock.advance(by: 0.6)
        await waitUntil { model.nearby.result != nil }
        await waitUntil { self.clock.sleeperCount == 1 }
    }

    // MARK: - Location

    func testFirstLaunchShowsPrimingCardAtCityCentre() {
        let model = makeModel()
        model.onAppear()
        XCTAssertEqual(model.locationState, .undecided)
        XCTAssertTrue(model.showsPrimingCard)
        XCTAssertNil(model.locationNote)
        assertCentre(model.cameraPosition, is: HomeModel.cityCentre)
        XCTAssertEqual(location.requests, 0, "the iOS prompt never appears unexplained")
    }

    func testAllowLocationPromptsThenCentresOnTheUser() async {
        let model = makeModel()
        model.onAppear()
        model.allowLocation()
        await waitUntil { model.locationState == .located }
        XCTAssertEqual(location.requests, 1)
        XCTAssertFalse(model.showsPrimingCard)
        assertCentre(model.cameraPosition, is: collegeGreen)
        XCTAssertTrue(model.canLocate)
        XCTAssertEqual(model.userLocation?.latitude, collegeGreen.latitude)
    }

    func testAllowLocationButDeniedFallsBackToCityCentre() async {
        location.answer = .denied
        let model = makeModel()
        model.onAppear()
        model.allowLocation()
        await waitUntil { model.locationState == .cityCentre }
        XCTAssertEqual(model.locationNote, "Showing city centre")
        assertCentre(model.cameraPosition, is: HomeModel.cityCentre)
        XCTAssertFalse(model.canLocate)
    }

    func testNotNowShowsCityCentre() {
        let model = makeModel()
        model.onAppear()
        model.notNow()
        XCTAssertEqual(model.locationState, .cityCentre)
        XCTAssertEqual(model.locationNote, "Showing city centre")
        XCTAssertFalse(model.showsPrimingCard)
        XCTAssertEqual(location.requests, 0)

        model.selectTab(.saved)
        XCTAssertNil(model.locationNote, "nothing on Saved depends on the map's place")
        model.selectTab(.bus)
        XCTAssertEqual(model.locationNote, "Showing city centre")
    }

    func testAlreadyAuthorisedLocatesOnAppear() async {
        location.authorizationStatus = .authorizedWhenInUse
        let model = makeModel()
        model.onAppear()
        XCTAssertFalse(model.showsPrimingCard, "no priming card while the first fix is coming")
        await waitUntil { model.locationState == .located }
        assertCentre(model.cameraPosition, is: collegeGreen)
        model.onAppear()
        XCTAssertEqual(location.requests, 1, "onAppear runs once")
    }

    func testARecentFixCentresTheMapBeforeTheNewOneArrives() {
        location.authorizationStatus = .authorizedWhenInUse
        location.userLocation = collegeGreen
        let model = makeModel()
        model.onAppear()
        assertCentre(model.cameraPosition, is: collegeGreen, "no detour through the city centre")
        XCTAssertEqual(model.locationState, .located)
    }

    func testARecentFixStandsWhenTheNewOneFails() async {
        location.authorizationStatus = .authorizedWhenInUse
        location.userLocation = collegeGreen
        location.fix = nil
        let model = makeModel()
        model.onAppear()
        await waitUntil { self.location.requests == 1 }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(model.locationState, .located)
        assertCentre(model.cameraPosition, is: collegeGreen)
    }

    // MARK: - A fix that lands late

    private let oldPlace = CLLocationCoordinate2D(latitude: 53.3800, longitude: -6.3000)

    /// Opens on a 4 km old fix, rows loaded, the new fix still to come.
    private func openOnOldFix() async -> HomeModel {
        location.authorizationStatus = .authorizedWhenInUse
        location.userLocation = oldPlace
        location.isHeld = true
        let model = makeModel()
        model.onAppear()
        await waitUntil { self.location.requests == 1 }
        model.mapCameraSettled(centre: oldPlace)
        await waitUntil { self.clock.sleeperCount == 1 }
        clock.advance(by: 0.6)
        await waitUntil { model.nearby.result != nil }
        await waitUntil { self.clock.sleeperCount == 1 }
        return model
    }

    /// The new fix lands and everything it starts has run.
    private func landFix() async {
        location.release()
        await drain()
    }

    func testLateFixMovesAnUntouchedMap() async {
        let model = await openOnOldFix()
        await landFix()
        assertCentre(model.cameraPosition, is: collegeGreen)
    }

    func testTappingMergedStopsZoomsInOnThemAndALateFixLeavesThatBe() async throws {
        let model = await openOnOldFix()
        let pins = [dameStreetStop, StopTarget(id: "next", name: "Dame Street (opposite)", lat: SampleData.dameStreet.lat + 0.0001,
                                               lon: SampleData.dameStreet.lon, mode: .bus)].map { HomeModel.MapPin(target: $0, isHighlighted: false) }
        let group = try XCTUnwrap(MapLayout.pinGroups(pins, metresPerPoint: 2).first)
        XCTAssertEqual(group.pins.count, 2)
        model.spread(group)
        assertCentre(model.cameraPosition, is: group.coordinate)
        XCTAssertLessThan(model.cameraPosition.region?.span.latitudeDelta ?? 1, HomeModel.homeSpan.latitudeDelta / 4, "close enough to tell them apart")
        await landFix()
        assertCentre(model.cameraPosition, is: group.coordinate, "the user chose this place")
    }

    func testLateFixLeavesAnOpenStopAndMovesWhereBackGoes() async {
        let model = await openOnOldFix()
        await openStop(model, dameStreetStop)
        await landFix()
        assertCentre(model.cameraPosition, is: dameStreetStop.coordinate, "the map stays on the stop")
        model.closeStop()
        assertCentre(model.cameraPosition, is: collegeGreen, "back goes to where the user is")
        await waitUntil { self.nearbySource.callCount == 2 }
        await drain()
        let calls = await nearbySource.calls
        XCTAssertEqual(calls.map(\.lat), [oldPlace.latitude, collegeGreen.latitude], "one fetch, for the place shown")
        XCTAssertFalse(model.nearby.hasPendingFetch)
    }

    func testLateFixLeavesAnOpenRouteAndUpdatesItsWalk() async throws {
        let model = await openOnOldFix()
        model.openFocus(departure: model.nearby.departures[0]) // at College Green
        let focus = try XCTUnwrap(model.focus)
        await waitUntil { self.focusSource.arrivalFetchCount == 1 && !focus.isLoading }
        await waitUntil { self.clock.sleeperCount == 1 }
        XCTAssertNil(focus.walkingMinutes, "over an hour from the old fix")
        let camera = model.cameraPosition
        location.fix = dameStreetStop.coordinate
        await landFix()
        XCTAssertEqual(model.cameraPosition, camera, "the map stays on the route")
        XCTAssertEqual(focus.walkingMinutes, 7)
        model.closeFocus()
        assertCentre(model.cameraPosition, is: dameStreetStop.coordinate)
    }

    func testLateFixLeavesAPan() async {
        let model = await openOnOldFix()
        let panned = CLLocationCoordinate2D(latitude: 53.3900, longitude: -6.3100)
        model.cameraPosition = .automatic // holds no region once the user moves the map
        model.mapCameraSettled(centre: panned)
        await waitUntil { self.clock.sleeperCount == 2 } // the refresh loop and the settle
        clock.advance(by: 0.6)
        await waitUntil { self.nearbySource.callCount == 2 }
        let camera = model.cameraPosition

        // A stop opened from the pan goes back to the pan, fix or no fix.
        await openStop(model, dameStreetStop)
        await landFix()
        model.closeStop()
        assertCentre(model.cameraPosition, is: panned)
        XCTAssertNotEqual(camera, model.cameraPosition)
    }

    func testLateFixDoesNotUndoAPanOnTheTimeline() async {
        let model = await openOnOldFix()
        model.cameraPosition = .automatic
        await landFix()
        XCTAssertEqual(model.cameraPosition, .automatic)
        XCTAssertEqual(model.locationState, .located)

        model.goNearMe()
        await drain()
        assertCentre(model.cameraPosition, is: collegeGreen, "the near me button always goes there")
    }

    /// What the map reports for a drag. The position binding changes only on
    /// the first one: after that it already holds no region.
    private func pan(_ model: HomeModel, to place: CLLocationCoordinate2D) {
        if model.cameraPosition != .automatic { model.cameraPosition = .automatic }
        model.mapStartedMoving()
        model.mapCameraSettled(centre: place)
    }

    private let howth = CLLocationCoordinate2D(latitude: 53.3870, longitude: -6.0650)

    func testPanAfterAllowWinsOverTheFix() async {
        location.isHeld = true
        let model = makeModel()
        model.onAppear()
        model.allowLocation()
        await waitUntil { self.location.requests == 1 }
        pan(model, to: howth)
        await landFix()
        XCTAssertEqual(model.cameraPosition, .automatic, "the map stays where the user took it")
        XCTAssertEqual(model.locationState, .located)
    }

    func testPlacePickedAfterNearMeWinsOverTheFix() async {
        let model = await openOnOldFix()
        await landFix()
        location.isHeld = true
        model.goNearMe()
        await waitUntil { self.location.requests == 2 }
        model.selectPlaceResult(PlaceResult(id: "h", name: "Howth", subtitle: nil, lat: howth.latitude, lon: howth.longitude))
        await landFix()
        assertCentre(model.cameraPosition, is: howth)
    }

    func testSecondPanAfterNearMeWinsOverTheFix() async {
        let model = await openOnOldFix()
        await landFix()
        pan(model, to: oldPlace)
        location.isHeld = true
        model.goNearMe()
        await waitUntil { self.location.requests == 2 }
        pan(model, to: howth)
        await landFix()
        XCTAssertEqual(model.cameraPosition, .automatic)
    }

    func testMapStillSlidingWhenNearMeIsTappedIsNotAChoice() async {
        let model = await openOnOldFix()
        await landFix()
        model.cameraPosition = .automatic
        model.mapStartedMoving()
        location.isHeld = true
        model.goNearMe()
        await waitUntil { self.location.requests == 2 }
        model.mapCameraSettled(centre: howth) // the flick from before the tap ends
        await landFix()
        assertCentre(model.cameraPosition, is: collegeGreen)
    }

    func testCityCentreNoteOnlyShowsThere() async {
        location.authorizationStatus = .authorizedWhenInUse
        location.isHeld = true
        location.fix = nil
        let model = makeModel()
        model.onAppear()
        await waitUntil { self.location.requests == 1 }
        pan(model, to: howth)
        await landFix()
        XCTAssertEqual(model.locationState, .cityCentre)
        XCTAssertNil(model.locationNote, "the map shows Howth")
        model.mapCameraSettled(centre: HomeModel.cityCentre)
        XCTAssertEqual(model.locationNote, "Showing city centre")
    }

    // MARK: - The route screen's camera

    private let route39A = RouteSearchResult(name: "39A", agencyId: "1", agencyName: "Dublin Bus", mode: .bus, headsignOutbound: "Ongar", headsignInbound: "UCD")

    func testRouteCameraMovesWithTheStopsNotTheVehicles() async {
        let model = makeModel(staticSource: StopsSource())
        await focusSource.holdVehicles()
        model.selectRouteResult(route39A)
        await waitUntil { self.focusSource.vehicleFetchCount == 1 }
        await drain()
        assertCentre(model.cameraPosition, is: StopsSource.stop.coordinate, "the vehicles are still out")
        pan(model, to: howth)
        await focusSource.releaseVehicles()
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain()
        XCTAssertEqual(model.cameraPosition, .automatic, "and their answer does not undo a pan")
        model.closeFocus()
    }

    func testRouteCameraMovesWhenARetryFindsTheStops() async throws {
        let source = StopsSource()
        await source.setError(URLError(.timedOut))
        let model = makeModel(staticSource: source)
        model.selectRouteResult(route39A)
        let focus = try XCTUnwrap(model.focus)
        await waitUntil { focus.errorMessage != nil && self.clock.sleeperCount == 1 }
        assertCentre(model.cameraPosition, is: HomeModel.cityCentre)
        await source.setError(nil)
        await focus.refresh()
        assertCentre(model.cameraPosition, is: StopsSource.stop.coordinate)
        model.closeFocus()
    }

    func testRouteCameraLeavesAPanMadeWhileTheStopsLoad() async {
        let source = StopsSource()
        await source.hold()
        let model = makeModel(staticSource: source)
        model.selectRouteResult(route39A)
        await waitUntil { source.fetches.value == 1 }
        pan(model, to: howth)
        await source.release()
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain()
        XCTAssertEqual(model.cameraPosition, .automatic)
        model.closeFocus()
    }

    /// 39A's line runs east through the stop at Ongar; a bus 2.3 km out is the next one coming.
    private var lineThroughOngar: [String: [RouteShape]] {
        ["39A": [RouteShape(direction: 0, coordinates: stride(from: -6.50, through: -6.40, by: 0.005).map { [53.3990, $0] }),
                 RouteShape(direction: 1, coordinates: stride(from: -6.40, through: -6.50, by: -0.005).map { [53.3990, $0] })]]
    }

    private func bus(_ id: String, lon: Double, direction: Int = 0) -> Vehicle {
        Vehicle(id: id, tripId: id, routeId: "39A", agencyId: "1", headsign: nil, direction: direction,
                latitude: 53.3990, longitude: lon, bearing: 90, timestamp: clock.now, mode: .bus)
    }

    private func westEdge(_ position: MapCameraPosition) -> Double {
        guard let region = position.region else { return .nan }
        return region.center.longitude - region.span.longitudeDelta / 2
    }

    func testRouteCameraTakesInTheNextBusOnceItIsKnown() async throws {
        let model = makeModel(staticSource: StopsSource(), shapes: lineThroughOngar)
        await focusSource.setVehicles([bus("next", lon: -6.47)])
        await focusSource.holdVehicles()
        model.selectRouteResult(route39A)
        await waitUntil { self.focusSource.vehicleFetchCount == 1 }
        await drain()
        XCTAssertGreaterThan(westEdge(model.cameraPosition), -6.47, "first the stop and the line leading to it")
        await focusSource.releaseVehicles()
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain()
        XCTAssertLessThan(westEdge(model.cameraPosition), -6.47, "then out to the bus coming")
        let framed = model.cameraPosition
        await focusSource.setVehicles([bus("next", lon: -6.49)])
        try await XCTUnwrap(model.focus).refresh()
        XCTAssertEqual(model.cameraPosition, framed, "once: the camera does not follow every refresh")
        model.closeFocus()
    }

    func testRouteCameraFramesTheOtherDirectionAfterAFlipButNotAPanMadeDuringIt() async throws {
        let source = StopsSource()
        let model = makeModel(staticSource: source, shapes: lineThroughOngar)
        model.selectRouteResult(route39A)
        await waitUntil { self.clock.sleeperCount == 1 }

        await source.hold()
        let flip = Task { await model.flipFocus() }
        await waitUntil { source.fetches.value == 2 }
        pan(model, to: howth)
        await source.release()
        await flip.value
        XCTAssertEqual(model.focus?.direction, 1)
        XCTAssertEqual(model.cameraPosition, .automatic, "a pan made while it loads wins")

        await model.flipFocus()
        XCTAssertEqual(model.focus?.direction, 0)
        assertCentre(model.cameraPosition, is: try XCTUnwrap(model.focus?.focusRegion?.center),
                     "⇄ asks for the other line, so it is framed even after a pan")
        model.closeFocus()
    }

    // MARK: - Mode zoom

    private func span(_ position: MapCameraPosition) -> Double? {
        position.region?.span.latitudeDelta
    }

    func testRailTabsZoomOutToShowTheirCircleAndBusZoomsBackIn() {
        let model = makeModel()
        model.mapCameraSettled(centre: collegeGreen, span: HomeModel.homeSpan)
        model.selectMode(.train)
        assertCentre(model.cameraPosition, is: collegeGreen, "the timeline's place stays")
        XCTAssertEqual(span(model.cameraPosition), HomeModel.span(for: .train).latitudeDelta)
        XCTAssertGreaterThan(HomeModel.span(for: .train).latitudeDelta * 111_320 * (1 - RouteFocusModel.searchFieldShare),
                             2 * TransportMode.train.nearbyRadiusMetres, "the 800 m circle fits below the search field")
        model.mapCameraSettled(centre: collegeGreen, span: HomeModel.span(for: .train))
        model.selectMode(.luas)
        XCTAssertEqual(span(model.cameraPosition), HomeModel.span(for: .luas).latitudeDelta)
        model.selectMode(.bus)
        XCTAssertEqual(span(model.cameraPosition), HomeModel.homeSpan.latitudeDelta, "untouched, so back to the bus zoom")
    }

    func testTabsKeepAZoomTheUserChose() {
        let model = makeModel()
        let wide = MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)
        model.cameraPosition = .automatic // a pinch
        model.mapCameraSettled(centre: collegeGreen, span: wide)
        model.selectMode(.train)
        XCTAssertEqual(model.cameraPosition, .automatic, "already shows the circle")
        model.selectMode(.bus)
        XCTAssertEqual(model.cameraPosition, .automatic, "zoomed out by hand: stays out")
    }

    func testFixThatNeverComesLeavesAnOpenStop() async {
        location.authorizationStatus = .authorizedWhenInUse
        location.isHeld = true
        location.fix = nil
        let model = makeModel()
        model.onAppear()
        await waitUntil { self.location.requests == 1 }
        await openStop(model, dameStreetStop)
        await landFix()
        assertCentre(model.cameraPosition, is: dameStreetStop.coordinate, "not the city centre")
        XCTAssertEqual(model.locationNote, "Showing city centre")
        model.closeStop()
        assertCentre(model.cameraPosition, is: HomeModel.cityCentre)
    }

    func testDeniedAtLaunchShowsCityCentre() {
        location.authorizationStatus = .denied
        let model = makeModel()
        model.onAppear()
        XCTAssertEqual(model.locationState, .cityCentre)
        XCTAssertFalse(model.showsPrimingCard)
    }

    func testPermissionRevokedWhileRunningKeepsMapAndDisablesNearMe() async {
        location.authorizationStatus = .authorizedWhenInUse
        let model = makeModel()
        model.onAppear()
        await waitUntil { model.locationState == .located }
        await loadTimeline(model)
        let before = model.cameraPosition

        location.authorizationStatus = .denied
        await waitUntil { model.locationState == .off }
        XCTAssertEqual(model.cameraPosition, before, "the map stays where it was")
        XCTAssertEqual(model.locationNote, "Location is off")
        XCTAssertFalse(model.canLocate)
        XCTAssertFalse(model.showsPrimingCard)
        XCTAssertEqual(nearbySource.callCount, 1, "no refetch; the timeline still follows the map")

        model.mapCameraSettled(centre: CLLocationCoordinate2D(latitude: 53.36, longitude: -6.26))
        XCTAssertTrue(model.nearby.hasPendingFetch, "everything still works by moving the map")

        // Turned back on in Settings: located again, and the map stays put.
        location.authorizationStatus = .authorizedWhenInUse
        await waitUntil { model.locationState == .located }
        XCTAssertEqual(model.cameraPosition, before)
        XCTAssertNil(model.locationNote)

        // "Allow Once" expiring reverts to not determined: off, no priming card.
        location.authorizationStatus = .notDetermined
        await waitUntil { model.locationState == .off }
        XCTAssertEqual(model.cameraPosition, before)
        XCTAssertFalse(model.showsPrimingCard)
        XCTAssertTrue(model.canLocate, "near me stays enabled: a tap asks again")
        XCTAssertEqual(location.requests, 2, "never re-prompts by itself")
    }

    func testGoNearMeRecentres() async {
        location.authorizationStatus = .authorizedWhenInUse
        let model = makeModel()
        model.onAppear()
        await waitUntil { model.locationState == .located }
        model.cameraPosition = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 53.40, longitude: -6.30), span: HomeModel.homeSpan))
        model.goNearMe()
        await waitUntil { self.location.requests == 2 }
        await waitUntil { self.centre(of: model.cameraPosition)?.latitude == self.collegeGreen.latitude }
    }

    // MARK: - Timeline and modes

    func testCameraSettledFeedsNearby() async {
        let model = makeModel()
        model.mapCameraSettled(centre: collegeGreen)
        XCTAssertEqual(model.centre.latitude, collegeGreen.latitude)
        XCTAssertTrue(model.nearby.hasPendingFetch)
    }

    func testSelectModeForwardsToBothModels() async {
        let model = makeModel()
        await loadTimeline(model)
        model.selectMode(.train)
        XCTAssertEqual(model.mode, .train)
        XCTAssertEqual(model.nearby.mode, .train)
        XCTAssertEqual(model.search.mode, .train)
        await waitUntil { model.nearby.departures.map(\.route) == ["DART"] }
    }

    func testScenePhaseForwardsToNearby() async {
        let model = makeModel()
        await loadTimeline(model)
        model.scenePhaseChanged(to: .background)
        await waitUntil { self.clock.sleeperCount == 0 }
        model.scenePhaseChanged(to: .active)
        await waitUntil { self.nearbySource.callCount == 2 }
    }

    func testRouteListsRefreshAtLaunchAndOnReturnWithoutOverlapping() async {
        let refreshes = AtomicInt()
        let clock = clock
        // Each refresh takes 1 s of test-clock time, so a test can act mid-refresh.
        let model = makeModel(refreshRoutes: {
            refreshes.value += 1
            await FakeNearbySource.wait(.seconds(1), on: clock)
        })
        model.onAppear()
        await waitUntil("launch refresh running") { refreshes.value == 1 && clock.sleeperCount == 1 }

        model.scenePhaseChanged(to: .background)
        model.scenePhaseChanged(to: .active)
        XCTAssertEqual(refreshes.value, 1, "no second refresh while the launch one runs")

        clock.advance(by: 1)
        await waitUntil("launch refresh done") { clock.sleeperCount == 0 }
        await waitUntil("refresh slot free") { !model.isRefreshingRoutes }
        model.scenePhaseChanged(to: .background)
        model.scenePhaseChanged(to: .active)
        await waitUntil("refreshed on return") { refreshes.value == 2 }
        clock.advance(by: 1)
        await waitUntil { !model.isRefreshingRoutes }
    }

    // MARK: - Search

    func testSearchStateAndCancel() {
        let model = makeModel()
        model.beginSearch()
        XCTAssertEqual(model.screen, .search)
        model.search.query = "col"
        model.cancelSearch()
        XCTAssertEqual(model.screen, .timeline)
        XCTAssertEqual(model.search.query, "")
    }

    func testSearchDuringFocusClosesFocusFirst() async {
        let model = makeModel()
        await loadTimeline(model)
        model.openFocus(departure: model.nearby.departures[0])
        XCTAssertNotNil(model.focus)
        await waitUntil("focus polling") { self.focusSource.arrivalFetchCount == 1 }
        await waitUntil("only focus sleeps") { self.clock.sleeperCount == 1 }

        model.beginSearch()
        XCTAssertEqual(model.screen, .search, "the field takes input, so its results must show")
        XCTAssertNil(model.focus)
        await waitUntil("nearby resumed") { self.nearbySource.callCount == 2 }
        assertCentre(model.cameraPosition, is: collegeGreen, "the map is back where the timeline was")

        model.cancelSearch()
        XCTAssertEqual(model.screen, .timeline)
    }

    func testStopResultOpensTheStopViewDirectly() async {
        let model = makeModel()
        await loadTimeline(model)
        model.beginSearch()
        let result = StopSearchResult(id: SampleData.taraStreet.id, name: "Tara Street", lat: SampleData.taraStreet.lat, lon: SampleData.taraStreet.lon, modes: [.train])
        model.selectStopResult(result)

        let expected = StopTarget(id: result.id, name: "Tara Street", lat: result.lat, lon: result.lon, mode: .train)
        XCTAssertEqual(model.screen, .stop(expected), "straight to the stop view, as the stop's own mode")
        XCTAssertEqual(model.mode, .bus, "the tab is unchanged")
        XCTAssertEqual(model.search.query, "")
        assertCentre(model.cameraPosition, is: result.coordinate)
        XCTAssertEqual(model.cameraPosition.region?.span.latitudeDelta, HomeModel.homeSpan.latitudeDelta, "at the home zoom")
        await waitUntil { model.stop?.departures.map(\.route) == ["DART"] }

        model.closeStop()
        XCTAssertEqual(model.screen, .timeline)
        assertCentre(model.cameraPosition, is: collegeGreen, "back where the timeline was")
    }

    func testPlaceResultFliesTheMap() {
        let model = makeModel()
        model.beginSearch()
        let place = PlaceResult(id: "p", name: "Phoenix Park", subtitle: nil, lat: 53.3559, lon: -6.3298)
        model.selectPlaceResult(place)
        XCTAssertEqual(model.screen, .timeline)
        assertCentre(model.cameraPosition, is: place.coordinate)
    }

    func testRouteResultOpensFocusWithoutAStop() async {
        let model = makeModel()
        model.beginSearch()
        let route = RouteSearchResult(name: "46A", agencyId: "1", agencyName: "Dublin Bus", mode: .bus, headsignOutbound: "Dún Laoghaire", headsignInbound: "Phoenix Park")
        model.selectRouteResult(route)
        let expected = RouteFocusTarget(route: route.ref, mode: .bus, direction: 0, headsign: "Dún Laoghaire", stop: nil)
        XCTAssertEqual(model.screen, .focus(expected))
        XCTAssertEqual(model.focus?.route, route.ref)
        XCTAssertEqual(model.search.query, "")

        model.closeFocus()
        XCTAssertEqual(model.screen, .timeline)
        XCTAssertTrue(model.nearby.hasPendingFetch, "nothing was fetched before focus: the timeline fetches where the map is")
    }

    func testSearchIsFromWhereTheTimelineIs() async {
        let model = makeModel()
        XCTAssertNil(model.search.near, "before the map settles there is nowhere to search from")
        await loadTimeline(model)
        XCTAssertEqual(model.search.near?.latitude, collegeGreen.latitude)
        model.openStop(dameStreetStop)
        model.mapCameraSettled(centre: dameStreetStop.coordinate)
        XCTAssertEqual(model.search.near?.latitude, collegeGreen.latitude, "the stop view's camera is not where the user is")
        model.beginSearch()
        XCTAssertEqual(model.search.near?.latitude, collegeGreen.latitude)
        XCTAssertEqual(model.search.near?.longitude, collegeGreen.longitude)
    }

    func testRouteThereResultOpensFocusAtItsStopInItsDirection() async {
        let model = makeModel()
        await loadTimeline(model)
        model.beginSearch()
        let result = RouteThereResult(name: "14", agencyId: "1", agencyName: "Dublin Bus", mode: .bus, direction: 1, headsign: "Dundrum Luas Station",
                                      headsigns: ["Dundrum Luas Station", "Dundrum Village"],
                                      from: .init(id: "8220DB000401", name: "Dame Street", lat: 53.3439, lon: -6.263, distanceMetres: 230),
                                      to: .init(id: "T", name: "Dundrum Luas"))
        model.selectRouteThereResult(result)
        var expected = RouteFocusTarget(route: RouteRef(name: "14", agencyId: "1"), mode: .bus, direction: 1, headsign: "Dundrum Luas Station",
                                        stop: FocusStop(id: "8220DB000401", name: "Dame Street", lat: 53.3439, lon: -6.263))
        expected.destinations = ["Dundrum Luas Station", "Dundrum Village"]
        XCTAssertEqual(model.screen, .focus(expected))
        XCTAssertEqual(model.search.query, "")
        await waitUntil { self.focusSource.arrivalFetchCount == 1 }

        model.closeFocus()
        XCTAssertEqual(model.screen, .timeline)
        assertCentre(model.cameraPosition, is: collegeGreen)
    }

    func testMergedStopResultOpensOneStopViewForAllItsStops() async throws {
        let model = makeModel()
        await loadTimeline(model)
        model.beginSearch()
        let result = StopSearchResult(id: SampleData.collegeGreen.id, name: "College Green", lat: SampleData.collegeGreen.lat, lon: SampleData.collegeGreen.lon,
                                      modes: [.bus], stopIds: [SampleData.collegeGreen.id, SampleData.dameStreet.id])
        let both = [SampleData.collegeGreen.id, SampleData.dameStreet.id].joined(separator: ",")
        let row = NearbyDeparture(route: "16", agencyId: "1", direction: 1, headsign: "Ballinteer", stopId: SampleData.dameStreet.id, distanceM: 0,
                                  times: [SampleData.time(5)])
        let info = StopInfo(id: SampleData.collegeGreen.id, name: "College Green", code: "400", lat: SampleData.collegeGreen.lat,
                            lon: SampleData.collegeGreen.lon, modes: [.bus])
        await stopSource.setResponse(StopDepartures(stop: info, departures: [row]), for: both)
        model.selectStopResult(result)

        guard case .stop(let target) = model.screen else { return XCTFail("expected the stop view") }
        XCTAssertEqual(target.memberIds, [SampleData.collegeGreen.id, SampleData.dameStreet.id])
        await waitUntil { model.stop?.departures.count == 1 }
        let calls = await stopSource.stopIds
        XCTAssertEqual(calls, [both], "one request for both stops")

        model.openFocus(departure: try XCTUnwrap(model.stop?.departures.first))
        guard case .focus(let focus) = model.screen else { return XCTFail("expected route focus") }
        XCTAssertEqual(focus.stop?.id, SampleData.dameStreet.id, "at the stop the row leaves from")
    }

    // MARK: - Route focus

    func testRouteResultDuringFocusReplacesItAndBackRestoresTheTimeline() async throws {
        let model = makeModel()
        await loadTimeline(model)
        model.openFocus(departure: model.nearby.departures[0])
        let first = try XCTUnwrap(model.focus)
        // Counted by vehicle fetches: the route result's focus has no stop
        // (the store has no stop lists), so it asks for no arrivals.
        await waitUntil("first focus polling") { self.focusSource.vehicleFetchCount == 1 }
        await waitUntil("only focus sleeps") { self.clock.sleeperCount == 1 }
        XCTAssertEqual(nearbySource.callCount, 1)

        let route = RouteSearchResult(name: "46A", agencyId: "1", agencyName: "Dublin Bus", mode: .bus, headsignOutbound: "Dún Laoghaire", headsignInbound: "Phoenix Park")
        model.selectRouteResult(route)
        let second = try XCTUnwrap(model.focus)
        XCTAssertFalse(first === second)
        XCTAssertEqual(second.route, route.ref)
        await waitUntil("second focus polling") { self.focusSource.vehicleFetchCount == 2 }
        await waitUntil("one focus loop") { self.clock.sleeperCount == 1 }

        // A first focus still polling would fetch again on the next tick.
        clock.advance(by: 30)
        await waitUntil("second focus refreshed") { self.focusSource.vehicleFetchCount >= 3 }
        for _ in 0..<50 {
            await Task.yield()
            _ = await focusSource.vehicleFetches
        }
        XCTAssertEqual(focusSource.vehicleFetchCount, 3, "the replaced focus stopped polling")
        XCTAssertEqual(nearbySource.callCount, 1, "the timeline stays paused across the replacement")

        model.closeFocus()
        XCTAssertEqual(model.screen, .timeline)
        assertCentre(model.cameraPosition, is: collegeGreen, "the timeline's camera, saved by the first focus")
        await waitUntil("nearby resumed") { self.nearbySource.callCount == 2 }
        await waitUntil("nearby polling") { self.clock.sleeperCount == 1 }
        for _ in 0..<50 {
            await Task.yield()
            _ = await nearbySource.calls
        }
        XCTAssertEqual(nearbySource.callCount, 2, "resumed once")
    }

    func testRowOpensFocusWithItsStopAndBackRestoresTheTimeline() async throws {
        let model = makeModel()
        // Once the user pans, the map's position binding holds no region;
        // the timeline's place comes from where the camera settled.
        model.cameraPosition = .automatic
        await loadTimeline(model)
        let wide = MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
        model.mapCameraSettled(centre: collegeGreen, span: wide) // zoomed out, same place
        XCTAssertFalse(model.nearby.hasPendingFetch)
        let row = model.nearby.departures[0]

        model.openFocus(departure: row)
        let expected = RouteFocusTarget(route: row.routeRef, mode: .bus, direction: 0, headsign: "Ongar", stop: FocusStop(SampleData.collegeGreen),
                                        rowTrips: Set(row.times.map(\.tripId)))
        XCTAssertEqual(model.screen, .focus(expected))
        let focus = try XCTUnwrap(model.focus)
        await waitUntil("focus loaded") { !focus.isLoading }
        await waitUntil("camera fits the stop") { self.centre(of: model.cameraPosition)?.latitude == SampleData.collegeGreen.lat }
        await waitUntil("focus polling") { self.focusSource.arrivalFetchCount == 1 }
        await waitUntil("only focus sleeps") { self.clock.sleeperCount == 1 } // nearby is paused while focus polls

        model.mapCameraSettled(centre: CLLocationCoordinate2D(latitude: 53.30, longitude: -6.20))
        XCTAssertFalse(model.nearby.hasPendingFetch, "the focus camera never refetches the timeline")

        model.closeFocus()
        XCTAssertEqual(model.screen, .timeline)
        XCTAssertNil(model.focus)
        assertCentre(model.cameraPosition, is: collegeGreen, "the map goes back to where the timeline was")
        XCTAssertEqual(model.cameraPosition.region?.span.latitudeDelta, wide.latitudeDelta, "at the timeline's zoom")
        let fetched = try XCTUnwrap(model.nearby.fetchedCentre)
        assertCentre(model.cameraPosition, is: fetched, "the resumed fetch is for the place the map shows")
        await waitUntil { self.nearbySource.callCount == 2 }
        let calls = await nearbySource.calls
        XCTAssertEqual(calls.last?.lat, collegeGreen.latitude)
        XCTAssertEqual(model.nearby.departures.count, 2, "rows are intact")
    }

    // MARK: - Stop view

    /// Opens the stop view for a stop and waits for its first answer.
    private func openStop(_ model: HomeModel, _ target: StopTarget) async {
        model.openStop(target)
        await waitUntil("stop loaded") { model.stop?.status == .loaded && model.stop?.target == target }
        await waitUntil("stop polling") { self.clock.sleeperCount == 1 }
    }

    /// Lets any wrongly running loop take its turn (no clock time passes).
    private func drain() async {
        for _ in 0..<50 {
            await Task.yield()
            _ = await stopSource.stopIds
        }
    }

    func testPinTapOpensTheStopViewAndPausesTheTimeline() async throws {
        let model = makeModel()
        await loadTimeline(model)
        await openStop(model, collegeGreenStop)

        XCTAssertEqual(model.screen, .stop(collegeGreenStop))
        let stop = try XCTUnwrap(model.stop)
        XCTAssertEqual(stop.departures.map(\.route), ["39A", "46A"])
        assertCentre(model.cameraPosition, is: collegeGreenStop.coordinate, "the map centres on the stop")
        XCTAssertEqual(stopSource.callCount, 1)

        clock.advance(by: 30)
        await waitUntil("stop refreshed") { self.stopSource.callCount == 2 }
        await waitUntil { self.clock.sleeperCount == 1 }
        XCTAssertEqual(nearbySource.callCount, 1, "the timeline is paused under the stop view")

        model.openStop(collegeGreenStop)
        XCTAssertTrue(model.stop === stop, "the same pin again changes nothing")

        // The user pans and zooms in the stop view: past the settle delay,
        // still no timeline fetch, but the zoom is kept for the next pin.
        let elsewhere = CLLocationCoordinate2D(latitude: 53.30, longitude: -6.20)
        let close = MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
        model.mapCameraSettled(centre: elsewhere, span: close)
        await drain()
        // NearbyModel's pause also blocks a settle timer; HomeModel's `.stop` return is defence in depth.
        XCTAssertEqual(clock.sleeperCount, 1, "only the stop view's loop sleeps: no settle timer for the timeline")
        clock.advance(by: 0.6)
        await drain()
        XCTAssertEqual(nearbySource.callCount, 1, "moving the map in the stop view never refetches the timeline")
        model.openStop(dameStreetStop)
        XCTAssertEqual(model.cameraPosition.region?.span.latitudeDelta, close.latitudeDelta, "the zoom set in the stop view is kept")

        model.closeStop()
        assertCentre(model.cameraPosition, is: collegeGreen, "the timeline's place, not where the stop view's map went")
        await waitUntil("nearby resumed") { self.nearbySource.callCount == 2 }
        let calls = await nearbySource.calls
        XCTAssertEqual(calls.last?.lat, collegeGreen.latitude)
    }

    func testPinOfTheStopOpenedBySearchKeepsTheStopView() async throws {
        let model = makeModel()
        await loadTimeline(model)
        model.beginSearch()
        // Search can name and place a stop slightly differently from its pin.
        let dame = SampleData.dameStreet
        model.selectStopResult(StopSearchResult(id: dame.id, name: "Dame St", lat: dame.lat + 0.0001, lon: dame.lon, modes: [.bus]))
        await waitUntil("stop polling") { model.stop?.status == .loaded && self.clock.sleeperCount == 1 }
        let stop = try XCTUnwrap(model.stop)

        model.openStop(dameStreetStop)
        XCTAssertTrue(model.stop === stop, "the open stop's pin changes nothing")
        XCTAssertEqual(stopSource.callCount, 1)

        model.openStop(StopTarget(dame, mode: .luas))
        XCTAssertFalse(model.stop === stop, "the same stop as another mode is another stop view")
        model.closeStop()
    }

    func testRowInStopViewOpensFocusAndBackReturnsToTheStopThenTheTimeline() async throws {
        let model = makeModel()
        model.cameraPosition = .automatic
        await loadTimeline(model)
        let wide = MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
        model.mapCameraSettled(centre: collegeGreen, span: wide) // zoomed out, same place
        await openStop(model, dameStreetStop)
        let stop = try XCTUnwrap(model.stop)
        XCTAssertEqual(model.cameraPosition.region?.span.latitudeDelta, wide.latitudeDelta, "a pin keeps the user's zoom")
        let row = try XCTUnwrap(stop.departures.first)

        model.openFocus(departure: row)
        let expected = RouteFocusTarget(route: row.routeRef, mode: .bus, direction: 1, headsign: "Ballinteer",
                                        stop: FocusStop(id: dameStreetStop.id, name: "Dame Street", lat: dameStreetStop.lat, lon: dameStreetStop.lon),
                                        rowTrips: Set(row.times.map(\.tripId)))
        XCTAssertEqual(model.screen, .focus(expected))
        XCTAssertTrue(model.stop === stop, "the stop view waits under focus (its back button says Back to stop)")
        await waitUntil("focus polling") { self.focusSource.arrivalFetchCount == 1 }
        await waitUntil("only focus sleeps") { self.clock.sleeperCount == 1 }
        clock.advance(by: 30)
        await waitUntil { self.focusSource.arrivalFetchCount == 2 }
        await waitUntil { self.clock.sleeperCount == 1 }
        XCTAssertEqual(stopSource.callCount, 1, "the stop view is paused under focus")
        XCTAssertEqual(nearbySource.callCount, 1, "and the timeline under both")

        model.closeFocus()
        XCTAssertEqual(model.screen, .stop(dameStreetStop), "back goes to the stop view, not the timeline")
        XCTAssertNil(model.focus)
        assertCentre(model.cameraPosition, is: dameStreetStop.coordinate, "centred on the stop again")
        XCTAssertEqual(model.cameraPosition.region?.span.latitudeDelta, wide.latitudeDelta, "at the user's zoom")
        await waitUntil("stop resumed with a fetch") { self.stopSource.callCount == 2 }
        await waitUntil { self.clock.sleeperCount == 1 }

        model.closeStop()
        XCTAssertEqual(model.screen, .timeline)
        XCTAssertNil(model.stop)
        assertCentre(model.cameraPosition, is: collegeGreen, "the camera saved when the stop view opened")
        XCTAssertEqual(model.cameraPosition.region?.span.latitudeDelta, wide.latitudeDelta)
        await waitUntil("nearby resumed") { self.nearbySource.callCount == 2 }
        XCTAssertEqual(model.nearby.departures.count, 2, "rows are intact")
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain()
        XCTAssertEqual(stopSource.callCount, 2, "the closed stop view stopped polling")
    }

    func testTappingAnotherPinSwitchesStopAndStopsTheOldOne() async throws {
        let model = makeModel()
        await loadTimeline(model)
        await openStop(model, collegeGreenStop)
        let first = try XCTUnwrap(model.stop)

        await openStop(model, dameStreetStop)
        let second = try XCTUnwrap(model.stop)
        XCTAssertFalse(first === second)
        XCTAssertEqual(model.screen, .stop(dameStreetStop))
        XCTAssertEqual(second.departures.map(\.route), ["16"])
        assertCentre(model.cameraPosition, is: dameStreetStop.coordinate)

        clock.advance(by: 30)
        await waitUntil { self.stopSource.callCount == 3 }
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain()
        let stopIds = await stopSource.stopIds
        XCTAssertEqual(stopIds, [collegeGreenStop.id, dameStreetStop.id, dameStreetStop.id], "the replaced stop view stopped polling")
        XCTAssertEqual(nearbySource.callCount, 1, "the timeline stays paused across the switch")

        model.closeStop()
        assertCentre(model.cameraPosition, is: collegeGreen, "the timeline's camera, saved by the first stop view")
        await waitUntil { self.nearbySource.callCount == 2 }
    }

    func testSwitchingStopBeforeTheFirstAnswerArrivesDropsThatAnswer() async throws {
        let model = makeModel()
        await loadTimeline(model)
        await stopSource.hold(collegeGreenStop.id)
        model.openStop(collegeGreenStop)
        let first = try XCTUnwrap(model.stop)
        await waitUntil("College Green asked, answer held") { self.stopSource.callCount == 1 }

        await openStop(model, dameStreetStop)
        await stopSource.release(collegeGreenStop.id)
        await waitUntil("College Green's late answer delivered") { self.stopSource.answerCount == 2 }
        await drain()

        XCTAssertEqual(model.screen, .stop(dameStreetStop))
        XCTAssertEqual(model.stop?.departures.map(\.route), ["16"], "the stop view shows Dame Street's rows")
        XCTAssertTrue(first.departures.isEmpty, "the replaced stop view dropped the late answer")
        XCTAssertEqual(first.status, .loading)
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain()
        XCTAssertEqual(stopSource.callCount, 2, "the replaced stop view never started polling")
        model.closeStop()
    }

    func testStopOpenedBeforeTheFirstFetchStillFetchesOnBack() async {
        let model = makeModel()
        model.openStop(collegeGreenStop)
        XCTAssertEqual(model.screen, .stop(collegeGreenStop))
        await waitUntil { model.stop?.status == .loaded }
        model.closeStop()
        XCTAssertEqual(model.screen, .timeline)
        XCTAssertTrue(model.nearby.hasPendingFetch, "nothing was fetched before the stop view: the timeline fetches where the map is")
    }

    func testPinTappedJustAfterAPanReturnsToThePannedPlace() async {
        let model = makeModel()
        await loadTimeline(model)
        let panned = CLLocationCoordinate2D(latitude: 53.3500, longitude: -6.2595)
        model.mapCameraSettled(centre: panned)
        model.openStop(dameStreetStop) // before the 0.6 s settle fires
        await waitUntil { model.stop?.status == .loaded }
        model.closeStop()
        assertCentre(model.cameraPosition, is: panned)
        await waitUntil { self.nearbySource.callCount == 2 }
        let calls = await nearbySource.calls
        XCTAssertEqual(calls.last?.lat, panned.latitude, "the rows are for the place the map shows")
    }

    func testScenePhaseInTheStopViewPausesTheStopNotTheTimeline() async {
        let model = makeModel()
        await loadTimeline(model)
        await openStop(model, collegeGreenStop)

        model.scenePhaseChanged(to: .background)
        await waitUntil { self.clock.sleeperCount == 0 }
        model.scenePhaseChanged(to: .active)
        await waitUntil { self.stopSource.callCount == 2 }
        await waitUntil { self.clock.sleeperCount == 1 }
        XCTAssertEqual(nearbySource.callCount, 1, "the timeline stays paused")
        model.closeStop()
    }

    func testStopViewShowsNoDistanceWithoutAuthorisation() async throws {
        location.authorizationStatus = .denied
        location.userLocation = collegeGreen // a fix from before location was turned off
        let model = makeModel()
        model.onAppear()
        await openStop(model, dameStreetStop)
        let stop = try XCTUnwrap(model.stop)
        XCTAssertNil(stop.distanceFromUser, "an old fix is not the user's location once location is off")
        XCTAssertEqual(stop.caption, "Stop 401")

        model.openFocus(departure: stop.departures[0])
        XCTAssertEqual(focusUserLocations.count, 1)
        XCTAssertNil(focusUserLocations[0], "route focus gets no walking time either")
        model.closeFocus()
        model.closeStop()
    }

    func testStopViewDistanceFollowsAuthorisationWhileOpen() async throws {
        location.authorizationStatus = .authorizedWhenInUse
        let model = makeModel()
        model.onAppear()
        await waitUntil { model.locationState == .located }
        await openStop(model, dameStreetStop)
        let stop = try XCTUnwrap(model.stop)
        let distance = try XCTUnwrap(stop.distanceFromUser)
        XCTAssertEqual(Double(distance), 432, accuracy: 5)
        XCTAssertEqual(stop.caption?.hasPrefix("Stop 401 · "), true)

        location.authorizationStatus = .denied
        await waitUntil("distance dropped on revoke") { stop.distanceFromUser == nil }
        XCTAssertEqual(stop.caption, "Stop 401")

        // Turned back on in Settings: the new fix brings the distance back.
        location.authorizationStatus = .authorizedWhenInUse
        await waitUntil("distance back") { stop.distanceFromUser == distance }

        // "Allow Once" expiring.
        location.authorizationStatus = .notDetermined
        await waitUntil("distance dropped on expiry") { stop.distanceFromUser == nil }
        model.closeStop()
    }

    func testReturnToTheForegroundRefreshesTheFixAndTheStopViewsDistance() async throws {
        location.authorizationStatus = .authorizedWhenInUse
        let model = makeModel()
        model.onAppear()
        await waitUntil { model.locationState == .located }
        await openStop(model, dameStreetStop)
        let stop = try XCTUnwrap(model.stop)
        XCTAssertNotNil(stop.distanceFromUser)

        location.fix = dameStreetStop.coordinate // the user walked to the stop
        model.scenePhaseChanged(to: .background)
        model.scenePhaseChanged(to: .active)
        await waitUntil("fresh fix requested") { self.location.requests == 2 }
        await waitUntil("caption follows the new fix") { stop.distanceFromUser == 0 }
        XCTAssertTrue(model.stop === stop, "the stop view is not rebuilt")
        model.closeStop()
    }

    func testReturnToTheForegroundWithoutAuthorisationAsksForNothing() async {
        for status in [CLAuthorizationStatus.notDetermined, .denied] {
            location.authorizationStatus = status
            let model = makeModel()
            model.onAppear()
            model.scenePhaseChanged(to: .background)
            model.scenePhaseChanged(to: .active)
            await drain()
            XCTAssertEqual(location.requests, 0, "no fix (and never the iOS prompt) when \(status.rawValue)")
        }
    }

    func testPinTappedDuringSearchClearsTheSearch() async {
        let model = makeModel()
        await loadTimeline(model)
        model.beginSearch()
        model.search.query = "dame"

        model.openStop(dameStreetStop)
        XCTAssertEqual(model.screen, .stop(dameStreetStop))
        XCTAssertEqual(model.search.query, "", "the search is over")
        await waitUntil { model.stop?.status == .loaded }

        model.closeStop()
        XCTAssertEqual(model.screen, .timeline)
        await waitUntil("nearby resumed") { self.nearbySource.callCount == 2 }
    }

    func testSearchDuringTheStopViewClosesItFirst() async {
        let model = makeModel()
        await loadTimeline(model)
        await openStop(model, collegeGreenStop)

        model.beginSearch()
        XCTAssertEqual(model.screen, .search)
        XCTAssertNil(model.stop)
        assertCentre(model.cameraPosition, is: collegeGreen)
        await waitUntil("nearby resumed") { self.nearbySource.callCount == 2 }
        model.cancelSearch()
        XCTAssertEqual(model.screen, .timeline)
    }

    func testSearchDuringFocusOverTheStopViewClosesBoth() async throws {
        let model = makeModel()
        await loadTimeline(model)
        await openStop(model, collegeGreenStop)
        let row = try XCTUnwrap(model.stop?.departures.first)
        model.openFocus(departure: row)
        await waitUntil { self.focusSource.arrivalFetchCount == 1 }

        model.beginSearch()
        XCTAssertEqual(model.screen, .search)
        XCTAssertNil(model.focus)
        XCTAssertNil(model.stop)
        await waitUntil("nearby resumed") { self.nearbySource.callCount == 2 }
        await drain()
        XCTAssertEqual(stopSource.callCount, 1, "the closed stop view did not resume on the way out")
    }

    func testClosingTheStopViewUnderFocusClosesFocusToo() async throws {
        let model = makeModel()
        await loadTimeline(model)
        await openStop(model, collegeGreenStop)
        let row = try XCTUnwrap(model.stop?.departures.first)
        model.openFocus(departure: row)
        await waitUntil("focus polling") { self.focusSource.arrivalFetchCount == 1 }
        await waitUntil("only focus sleeps") { self.clock.sleeperCount == 1 }

        model.closeStop()
        XCTAssertEqual(model.screen, .timeline)
        XCTAssertNil(model.focus, "never on the timeline with focus still open")
        XCTAssertNil(model.stop)
        assertCentre(model.cameraPosition, is: collegeGreen, "the camera saved when the stop view opened")
        await waitUntil("nearby resumed") { self.nearbySource.callCount == 2 }
        await waitUntil("only the timeline sleeps") { self.clock.sleeperCount == 1 }
        clock.advance(by: 30)
        await waitUntil { self.nearbySource.callCount == 3 }
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain()
        XCTAssertEqual(focusSource.arrivalFetchCount, 1, "the closed focus stopped polling")
        XCTAssertEqual(stopSource.callCount, 1, "the closed stop view did not resume")
    }

    func testStopOpenedOverFocusFromTheTimelineClosesFocus() async throws {
        let model = makeModel()
        await loadTimeline(model)
        let route = RouteSearchResult(name: "46A", agencyId: "1", agencyName: "Dublin Bus", mode: .bus, headsignOutbound: "Dún Laoghaire", headsignInbound: "Phoenix Park")
        model.selectRouteResult(route)
        await waitUntil("focus polling") { self.focusSource.vehicleFetchCount == 1 }
        await waitUntil("only focus sleeps") { self.clock.sleeperCount == 1 }
        XCTAssertNil(model.stop, "focus from the timeline has no stop view to go back to")

        model.openStop(collegeGreenStop)
        XCTAssertEqual(model.screen, .stop(collegeGreenStop))
        XCTAssertNil(model.focus)
        await waitUntil("stop loaded") { model.stop?.status == .loaded }
        await waitUntil { self.clock.sleeperCount == 1 }
        clock.advance(by: 30)
        await waitUntil { self.stopSource.callCount == 2 }
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain()
        XCTAssertEqual(focusSource.vehicleFetchCount, 1, "the closed focus stopped polling")
        XCTAssertEqual(nearbySource.callCount, 1, "the timeline stays paused")

        model.closeStop()
        XCTAssertEqual(model.screen, .timeline)
        assertCentre(model.cameraPosition, is: collegeGreen, "the camera saved when focus opened")
        await waitUntil("nearby resumed") { self.nearbySource.callCount == 2 }
    }

    func testStopOpenedOverFocusFromTheStopViewResumesOrReplacesIt() async throws {
        let model = makeModel()
        await loadTimeline(model)
        await openStop(model, collegeGreenStop)
        let first = try XCTUnwrap(model.stop)
        let row = try XCTUnwrap(first.departures.first)
        model.openFocus(departure: row)
        await waitUntil("focus polling") { self.focusSource.arrivalFetchCount == 1 }
        await waitUntil("only focus sleeps") { self.clock.sleeperCount == 1 }

        model.openStop(collegeGreenStop)
        XCTAssertEqual(model.screen, .stop(collegeGreenStop), "never left in focus with no focus model")
        XCTAssertNil(model.focus)
        XCTAssertTrue(model.stop === first, "the same stop view, resumed")
        await waitUntil("stop resumed with a fetch") { self.stopSource.callCount == 2 }
        await waitUntil { self.clock.sleeperCount == 1 }

        model.openFocus(departure: row)
        await waitUntil { self.focusSource.arrivalFetchCount == 2 }
        await waitUntil { self.clock.sleeperCount == 1 }
        model.openStop(dameStreetStop)
        XCTAssertEqual(model.screen, .stop(dameStreetStop))
        XCTAssertNil(model.focus)
        let second = try XCTUnwrap(model.stop)
        XCTAssertFalse(first === second)
        await waitUntil { second.status == .loaded }
        await waitUntil { self.clock.sleeperCount == 1 }
        await drain()
        let stopIds = await stopSource.stopIds
        XCTAssertEqual(stopIds, [collegeGreenStop.id, collegeGreenStop.id, dameStreetStop.id], "the replaced stop view never fetched again")
        XCTAssertEqual(focusSource.arrivalFetchCount, 2, "the closed focus stopped polling")
        XCTAssertEqual(nearbySource.callCount, 1, "the timeline stays paused throughout")

        model.closeStop()
        assertCentre(model.cameraPosition, is: collegeGreen, "the camera saved when the first stop view opened")
        await waitUntil("nearby resumed") { self.nearbySource.callCount == 2 }
    }

    func testLuasPinsComeFromStationsAndFallBackToNearbyStops() async {
        let model = makeModel()
        await loadTimeline(model)
        XCTAssertEqual(model.pins.map(\.id), [SampleData.collegeGreen.id, SampleData.dameStreet.id], "bus pins are /nearby's stops")
        XCTAssertEqual(model.pins.first?.mode, .bus)

        await stationSource.setError(URLError(.notConnectedToInternet))
        model.selectMode(.luas)
        await waitUntil { model.nearby.departures.map(\.route) == ["Red"] }
        await waitUntil("stations asked and failed") { self.stationSource.callCount == 1 && !model.stations.isLoading(.luas) }
        XCTAssertEqual(model.pins.map(\.id), [SampleData.abbeyStreet.id], "/stations failed: /nearby's stops are the pins")
        XCTAssertEqual(model.pins.first?.mode, .luas)

        await stationSource.setError(nil)
        model.selectMode(.bus)
        model.selectMode(.luas)
        await waitUntil("stations loaded on the next selection") { model.pins.map(\.id) == ["LUAS-ABB", "LUAS-JER"] }
        XCTAssertEqual(stationSource.callCount, 2)

        model.selectMode(.bus)
        await waitUntil { model.pins.map(\.id) == [SampleData.collegeGreen.id, SampleData.dameStreet.id] }
        model.selectMode(.luas)
        XCTAssertEqual(model.pins.map(\.id), ["LUAS-ABB", "LUAS-JER"], "kept for the session, bus never uses it")
        XCTAssertEqual(stationSource.callCount, 2, "one fetch per mode")
        let modes = await stationSource.modes
        XCTAssertEqual(modes, [.luas, .luas])
    }

    func testMapPinsHighlightTheStopViewsStopAndAddItWhenMissing() async throws {
        let model = makeModel()
        await loadTimeline(model)
        let ids = [SampleData.collegeGreen.id, SampleData.dameStreet.id]
        XCTAssertEqual(model.mapPins.map(\.id), ids)
        XCTAssertEqual(model.mapPins.map(\.target), model.pins)
        XCTAssertFalse(model.mapPins.contains { $0.isHighlighted }, "nothing is highlighted on the timeline")

        await openStop(model, dameStreetStop)
        XCTAssertEqual(model.mapPins.map(\.id), ids, "a pin's own stop is not drawn twice")
        XCTAssertEqual(model.mapPins.filter(\.isHighlighted).map(\.id), [SampleData.dameStreet.id])

        // A stop reached by search can lie outside the pins fetched for the timeline's place.
        let tara = StopTarget(SampleData.taraStreet, mode: .train)
        await openStop(model, tara)
        XCTAssertEqual(model.pins.map(\.id), ids, "the mode's own pins are unchanged")
        XCTAssertEqual(model.mapPins.map(\.id), ids + [tara.id], "the stop view's stop still gets its pin")
        XCTAssertEqual(model.mapPins.last?.target, tara)
        XCTAssertEqual(model.mapPins.filter(\.isHighlighted).map(\.id), [tara.id])

        model.closeStop()
        XCTAssertEqual(model.mapPins.map(\.id), ids)
        XCTAssertFalse(model.mapPins.contains { $0.isHighlighted })
    }

    // MARK: - Saved tab

    func testSavedTabPausesTheTimelineShowsSavedPinsAndIsRemembered() async {
        favourites.save(SavedStop(dameStreetStop))
        let model = makeModel()
        model.onAppear()
        await loadTimeline(model)
        XCTAssertEqual(model.tab, .bus)
        XCTAssertTrue(model.showsCentreMarker)
        XCTAssertEqual(model.mapPins.map(\.isSaved), [false, true], "Dame Street's pin carries a star")

        model.selectTab(.saved)
        XCTAssertEqual(favourites.lastTab, .saved)
        XCTAssertFalse(model.showsCentreMarker, "no marker or circle on Saved")
        XCTAssertEqual(model.mapPins.map(\.id), [dameStreetStop.id], "the saved stops are the pins")
        XCTAssertTrue(model.mapPins[0].isSaved)
        await waitUntil("Saved fetches its stop") { self.stopSource.callCount == 1 }
        await waitUntil { self.clock.sleeperCount == 1 }
        clock.advance(by: 30)
        await waitUntil { self.stopSource.callCount == 2 }
        XCTAssertEqual(nearbySource.callCount, 1, "the timeline waits")

        // The map moves on Saved; the timeline fetches there when Bus comes back.
        let elsewhere = CLLocationCoordinate2D(latitude: 53.35, longitude: -6.27)
        model.mapCameraSettled(centre: elsewhere)
        await waitUntil { self.clock.sleeperCount == 1 }
        clock.advance(by: 1)
        XCTAssertEqual(nearbySource.callCount, 1)
        model.selectTab(.bus)
        await waitUntil { self.nearbySource.callCount == 2 }
        let call = await nearbySource.calls.last
        XCTAssertEqual(call?.lat ?? 0, elsewhere.latitude, accuracy: 1e-9)
        XCTAssertTrue(model.showsCentreMarker)
        XCTAssertEqual(favourites.lastTab, .bus)
        let stopCalls = stopSource.callCount
        await waitUntil { self.clock.sleeperCount == 1 }
        clock.advance(by: 30)
        await waitUntil { self.nearbySource.callCount == 3 }
        XCTAssertEqual(stopSource.callCount, stopCalls, "Saved stops polling off its tab")
    }

    func testLaunchOnTheLastTab() async {
        favourites.lastTab = .saved
        let saved = makeModel()
        XCTAssertEqual(saved.tab, .saved)
        XCTAssertEqual(saved.mode, .bus)
        saved.onAppear()
        saved.mapCameraSettled(centre: collegeGreen)
        clock.advance(by: 1)
        await waitUntil { self.clock.sleeperCount == 1 } // Saved's loop; nothing saved
        XCTAssertEqual(nearbySource.callCount, 0, "the timeline does not fetch under Saved")
        saved.selectTab(.bus)
        await waitUntil("the timeline fetches where the map settled") { self.nearbySource.callCount == 1 }

        favourites.lastTab = .luas
        let luas = makeModel()
        XCTAssertEqual(luas.tab, .luas)
        XCTAssertEqual(luas.mode, .luas)
        XCTAssertEqual(luas.nearby.mode, .luas)
        XCTAssertEqual(luas.search.mode, .luas)
    }

    func testStopViewStarSavesWithUndo() async {
        let model = makeModel()
        model.openStop(collegeGreenStop)
        await waitUntil { model.stop?.status == .loaded }
        XCTAssertFalse(model.isStopSaved)

        model.toggleSavedStop()
        XCTAssertTrue(model.isStopSaved)
        XCTAssertEqual(model.saveNote, HomeModel.SaveNote(item: .stop, isSaved: true))
        XCTAssertEqual(model.saveNote?.text, "Saved")
        XCTAssertEqual(favourites.saved.stops.map(\.stop.name), ["College Green"])
        model.undoSaveNote()
        XCTAssertFalse(model.isStopSaved)
        XCTAssertNil(model.saveNote)

        model.toggleSavedStop()
        await waitUntil { self.clock.sleeperCount == 2 } // the stop's loop and the note
        clock.advance(by: 4)
        await waitUntil("the note goes after 4 s") { model.saveNote == nil }
        XCTAssertTrue(model.isStopSaved, "and the stop stays saved")

        favourites.save(SavedStop(dameStreetStop))
        model.toggleSavedStop()
        XCTAssertEqual(model.saveNote?.text, "Removed")
        XCTAssertFalse(model.isStopSaved)
        model.undoSaveNote()
        XCTAssertEqual(favourites.saved.stops.map(\.stop.id), [collegeGreenStop.id, dameStreetStop.id], "Undo puts it back where it was")

        model.toggleSavedStop()
        XCTAssertNotNil(model.saveNote)
        model.closeStop()
        XCTAssertNil(model.saveNote, "leaving the stop view takes the note away")
    }

    func testRouteFocusStarSavesTheRowsRunAndOpensAsSaved() async throws {
        let model = makeModel(staticSource: StopsSource()) // after ⇄, the stop is the list's
        await loadTimeline(model)
        model.openFocus(departure: model.nearby.departures[0]) // 39A to Ongar at College Green
        await waitUntil { model.focus?.isLoading == false }
        XCTAssertFalse(model.isFocusSaved)

        model.toggleSavedRoute()
        XCTAssertTrue(model.isFocusSaved)
        XCTAssertEqual(model.saveNote, HomeModel.SaveNote(item: .route, isSaved: true))
        let saved = try XCTUnwrap(favourites.saved.routes.first)
        XCTAssertEqual(saved.route, RouteRef(name: "39A", agencyId: "1"))
        XCTAssertEqual(saved.direction, 0)
        XCTAssertEqual(saved.stop.id, SampleData.collegeGreen.id)
        XCTAssertEqual(saved.destinations, ["Ongar"], "the row's run")
        XCTAssertEqual(saved.headsign, "Ongar")

        await model.flipFocus()
        XCTAssertFalse(model.isFocusSaved, "the other direction is not saved")
        XCTAssertEqual(model.focus?.savedRoute?.destinations, [], "after ⇄ every trip is listed")
        XCTAssertEqual(model.focus?.savedRoute?.stop.id, StopsSource.stop.id)
        model.closeFocus()

        // From the Saved tab: focus as saved, and back returns to Saved.
        model.selectTab(.saved)
        await waitUntil { self.focusSource.arrivalFetchCount >= 1 }
        model.openSavedRoute(saved)
        guard case .focus(let target) = model.screen else { return XCTFail("expected route focus") }
        XCTAssertEqual(target.narrowedTo, ["Ongar"])
        await waitUntil { model.focus?.isLoading == false }
        XCTAssertTrue(model.isFocusSaved)
        model.closeFocus()
        XCTAssertEqual(model.screen, .timeline)
        XCTAssertEqual(model.tab, .saved)
    }

    func testOpeningASavedStopPausesSavedAndBackResumesIt() async {
        favourites.save(SavedStop(dameStreetStop))
        favourites.lastTab = .saved
        let model = makeModel()
        model.onAppear()
        await waitUntil { self.stopSource.callCount == 1 }
        await waitUntil { self.clock.sleeperCount == 1 }

        model.openSavedStop(favourites.saved.stops[0])
        XCTAssertEqual(model.screen, .stop(dameStreetStop))
        await waitUntil("the stop view's own fetch") { self.stopSource.callCount == 2 }
        await waitUntil("only the stop view polls") { self.clock.sleeperCount == 1 }
        XCTAssertTrue(model.isStopSaved)

        model.closeStop()
        await waitUntil("Saved polls again on return") { self.clock.sleeperCount == 1 }
        XCTAssertEqual(stopSource.callCount, 2, "back within 10 s of its refresh: nothing new to fetch")
        clock.advance(by: 30)
        await waitUntil("then on its 30 s pace") { self.stopSource.callCount == 3 }
        XCTAssertEqual(nearbySource.callCount, 0, "the timeline stays paused under Saved")
    }

    func testStarIsAnnouncedAndTheNoteStaysWhileVoiceOverRuns() async {
        let model = makeModel()
        model.openStop(collegeGreenStop)
        await waitUntil { model.stop?.status == .loaded }
        await waitUntil { self.clock.sleeperCount == 1 }

        model.toggleSavedStop()
        XCTAssertEqual(announcements, ["Saved"])
        model.undoSaveNote()
        XCTAssertEqual(announcements, ["Saved"], "Undo says nothing more: the star's label changes")

        voiceOverRunning = true
        model.toggleSavedStop()
        XCTAssertEqual(announcements, ["Saved", "Saved"])
        clock.advance(by: 60) // well past the note's 4 s
        await waitUntil { self.stopSource.callCount == 2 }
        await waitUntil { self.clock.sleeperCount == 1 }
        XCTAssertNotNil(model.saveNote, "the note stays while VoiceOver runs")
        model.toggleSavedStop()
        XCTAssertEqual(announcements.last, "Removed")
        XCTAssertEqual(model.saveNote?.text, "Removed")
        model.closeStop()
        XCTAssertNil(model.saveNote, "leaving takes it away")
    }

    func testRouteStarMatchesTheSavedRunAfterFlippingBack() async throws {
        let model = makeModel(staticSource: CollegeGreenStopsSource())
        await loadTimeline(model)
        model.openFocus(departure: model.nearby.departures[0]) // 39A to Ongar at College Green
        await waitUntil { model.focus?.isLoading == false }
        model.toggleSavedRoute()
        XCTAssertEqual(favourites.saved.routes.map(\.destinations), [["Ongar"]])

        await model.flipFocus()
        XCTAssertFalse(model.isFocusSaved, "the other direction")
        await model.flipFocus()
        XCTAssertEqual(model.focus?.savedRoute?.destinations, [], "back again, every trip is listed")
        XCTAssertTrue(model.isFocusSaved, "but the same route, direction and stop is saved: the star is filled")

        model.toggleSavedRoute()
        XCTAssertTrue(favourites.saved.routes.isEmpty, "tapping it removes the saved run, not adds another")
        XCTAssertEqual(model.saveNote?.text, "Removed")
        model.undoSaveNote()
        XCTAssertEqual(favourites.saved.routes.map(\.destinations), [["Ongar"]], "Undo puts back the run that was saved")
    }

    // MARK: - Journeys

    func testAJourneyCardOpensTheJourneyViewAndBackIsSaved() async {
        favourites.save(JourneySamples.toStephensGreen)
        favourites.lastTab = .saved
        let model = makeModel()
        model.onAppear()
        model.mapCameraSettled(centre: collegeGreen)
        await waitUntil { model.saved.lastUpdated != nil }

        model.openJourney(JourneySamples.toStephensGreen)
        XCTAssertEqual(model.screen, .journey("J"))
        XCTAssertEqual(model.openJourney?.name, "To St. Stephen's Green")
        XCTAssertNotNil(model.journey)
        XCTAssertFalse(model.showsCentreMarker)
        await waitUntil("the map frames the legs") { self.centre(of: model.cameraPosition).map { abs($0.latitude - 53.31) < 0.03 } == true }

        model.mapCameraSettled(centre: JourneySamples.dundrum.coordinate)
        XCTAssertEqual(model.search.near?.latitude ?? 0, collegeGreen.latitude, accuracy: 1e-6, "the journey's camera is not the timeline's place")

        model.closeJourney()
        XCTAssertEqual(model.screen, .timeline)
        XCTAssertEqual(model.tab, .saved)
        XCTAssertNil(model.journey)
        XCTAssertNil(model.journeyId)
        assertCentre(model.cameraPosition, is: collegeGreen, "Saved's camera comes back")
    }

    func testALegOpensRouteFocusAndBackReturnsToTheJourney() async {
        favourites.save(JourneySamples.toStephensGreen)
        favourites.lastTab = .saved
        let model = makeModel()
        model.onAppear()
        model.openJourney(JourneySamples.toStephensGreen)

        model.openJourneyLeg(JourneySamples.fourteen)
        guard case .focus(let target) = model.screen else { return XCTFail("expected route focus") }
        XCTAssertEqual(target.route, RouteRef(name: "14", agencyId: "1"))
        XCTAssertEqual(target.stop?.id, JourneySamples.ballinteer.id)
        XCTAssertEqual(target.narrowedTo, ["Dundrum Luas"])
        XCTAssertNotNil(model.journey, "the journey waits under focus")

        model.closeFocus()
        XCTAssertEqual(model.screen, .journey("J"))
        XCTAssertNil(model.focus)

        model.openJourneyLeg(JourneySamples.greenFromDundrum)
        model.beginSearch()
        XCTAssertEqual(model.screen, .search, "search closes focus and the journey under it")
        XCTAssertNil(model.journeyId)
    }

    func testDeletingTheOpenJourneyGoesBackToSaved() {
        favourites.save(JourneySamples.toStephensGreen)
        favourites.lastTab = .saved
        let model = makeModel()
        model.onAppear()
        model.openJourney(JourneySamples.toStephensGreen)
        var renamed = JourneySamples.toStephensGreen
        renamed.name = "Work"
        favourites.update(renamed)
        XCTAssertEqual(model.openJourney?.name, "Work", "an edit shows at once")

        model.deleteOpenJourney()
        XCTAssertEqual(model.screen, .timeline)
        XCTAssertTrue(favourites.saved.journeys.isEmpty)
    }

    func testDeletingEveryWayClosesTheJourneyView() {
        favourites.save(JourneySamples.toStephensGreen)
        favourites.lastTab = .saved
        let model = makeModel()
        model.onAppear()
        model.openJourney(JourneySamples.toStephensGreen)
        var edited = JourneySamples.toStephensGreen
        edited.ways = []
        model.updateOpenJourney(edited)
        XCTAssertEqual(model.screen, .timeline, "not a journey view with nothing in it")
        XCTAssertNil(model.journeyId)
        XCTAssertTrue(favourites.saved.journeys.isEmpty)
    }

    func testDeletingAWayTakesItOffTheMap() async {
        favourites.save(JourneySamples.toStephensGreen)
        favourites.lastTab = .saved
        let model = makeModel()
        model.onAppear()
        model.openJourney(JourneySamples.toStephensGreen)
        await waitUntil { model.journey?.lines.count == 4 }
        var edited = JourneySamples.toStephensGreen
        edited.ways.remove(at: 1)
        model.updateOpenJourney(edited)
        XCTAssertEqual(model.openJourney?.ways.map(\.id), ["A"])
        await waitUntil { model.journey?.lines.count == 2 }
        XCTAssertEqual(model.journey?.lines.map(\.route), ["14", "Green"])
        XCTAssertEqual(model.journey?.stops.contains(JourneySamples.balally), false)
    }

    func testRenamingWhileTheMapLoadsStillDrawsIt() async {
        let model = JourneyModel(journey: JourneySamples.toStephensGreen, shapes: RouteShapeService(shapes: [:]), source: focusSource, clock: clock.appClock)
        let starting = Task { await model.start() }
        await Task.yield() // the lines are loading
        var renamed = JourneySamples.toStephensGreen
        renamed.name = "Work"
        await model.update(renamed)
        await starting.value
        XCTAssertEqual(model.lines.count, 4)
        model.stop()
    }

    func testACoveredJourneyDoesNotPollVehiclesAfterTheBackground() async {
        favourites.save(JourneySamples.toStephensGreen)
        favourites.lastTab = .saved
        let model = makeModel()
        model.onAppear()
        model.openJourney(JourneySamples.toStephensGreen)
        await waitUntil { self.focusSource.vehicleFetchCount == 1 }
        model.openJourneyLeg(JourneySamples.fourteen)
        await waitUntil { self.focusSource.vehicleFetchCount == 2 && model.focus?.isLoading == false } // route focus's own
        model.scenePhaseChanged(to: .background)
        model.scenePhaseChanged(to: .active)
        await waitUntil { self.focusSource.vehicleFetchCount >= 3 }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(focusSource.vehicleFetchCount, 3, "route focus asks once; the journey under it waits")
        model.closeFocus()
        await waitUntil { self.focusSource.vehicleFetchCount == 4 }
    }

    func testAJourneyOpensOnlyFromSaved() {
        let model = makeModel()
        model.openJourney(JourneySamples.toStephensGreen)
        XCTAssertEqual(model.screen, .timeline, "the Bus tab has no journeys")
    }

    func testThenBuildsAJourneyFromRouteFocusAndSavesWithUndo() async throws {
        let model = makeModel(staticSource: CollegeGreenStopsSource())
        await loadTimeline(model)
        model.openFocus(departure: model.nearby.departures[0]) // 39A to Ongar at College Green
        await waitUntil { model.focus?.isLoading == false }
        XCTAssertEqual(model.focus?.stopsAfterHighlighted.map(\.id), [StopsSource.stop.id])

        model.beginJourneyBuilder()
        let builder = try XCTUnwrap(model.builder)
        XCTAssertEqual(builder.step, .getOff)
        XCTAssertEqual(builder.pending?.route, RouteRef(name: "39A", agencyId: "1"))
        XCTAssertEqual(builder.pending?.destinations, ["Ongar"], "a bus keeps the row's run")

        await builder.getOff(at: builder.stopChoices[0])
        XCTAssertEqual(builder.step, .thenTake)
        await waitUntil { !builder.isLoading }
        // The fake answers College Green's rows wherever it is asked: none within 400 m of Ongar.
        XCTAssertTrue(builder.routeChoices.isEmpty)
        builder.back()
        XCTAssertEqual(builder.step, .getOff)
        XCTAssertTrue(builder.legs.isEmpty)

        model.endBuilder()
        XCTAssertNil(model.builder)
        model.closeFocus()
        XCTAssertNil(model.builder)
    }
}
