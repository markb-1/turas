import Combine
import CoreLocation
import SwiftUI
import XCTest
@testable import Turas

/// Hosts each component once so a crash in a body (a missing colour set,
/// a force unwrap) fails here instead of on a device. Layout is not
/// asserted; the UI smoke test takes screenshots.
@MainActor
final class ComponentRenderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_791_630_000)

    private func render<V: View>(_ view: V, file: StaticString = #filePath, line: UInt = #line) {
        let controller = UIHostingController(rootView: view)
        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
        controller.view.layoutIfNeeded()
        XCTAssertGreaterThan(controller.view.bounds.width, 0, file: file, line: line)
    }

    private var departure: NearbyDeparture {
        NearbyDeparture(route: "39A", agencyId: "1", direction: 0, headsign: "Ongar", stopId: "S", distanceM: 90, times: [
            DepartureTime(tripId: "a", at: now.addingTimeInterval(120), delay: 0, source: .live, cancelled: false),
            DepartureTime(tripId: "b", at: now.addingTimeInterval(14 * 60), delay: 0, source: .realtime, cancelled: false),
            DepartureTime(tripId: "c", at: now.addingTimeInterval(27 * 60), delay: 0, source: .timetable, cancelled: true),
        ])
    }

    func testComponentsRender() async {
        render(RouteBadge(route: "39A", mode: .bus))
        render(RouteBadge(route: "Green", mode: .luas))
        render(TimeStack(times: departure.times, now: now))
        render(TimeStack(times: [], now: now))
        let late = DepartureTime(tripId: "l", at: now.addingTimeInterval(120), delay: 240, source: .realtime, cancelled: false)
        render(TimeStack(times: [late], now: now))
        render(DepartureCard(departure: departure, stopName: "College Green", mode: .bus, now: now))
        render(DepartureCard(departure: departure, stopName: "College Green", mode: .bus, now: now).dynamicTypeSize(.accessibility5))
        render(DepartureCard(departure: departure, stopName: nil, mode: .bus, now: now, identifierPrefix: "stop.row"))
        render(CentreMarker(isLifted: false))
        render(CentreMarker(isLifted: true))
        render(StopPin(name: "College Green", showsLabel: true, isHighlighted: true))
        render(ModeTabs(selected: .luas, onSelect: { _ in }))
        render(ModeTabs(selected: .luas, onSelect: { _ in }).dynamicTypeSize(.accessibility5))
        let search = SearchModel(source: FakeSearchSource(), places: NoPlaceSearch(), clock: ManualClock().appClock)
        render(SearchField(search: search, isActive: true, onBegin: {}, onCancel: {}))
        render(PrimingCard(onAllow: {}, onNotNow: {}))
        render(StatusBanner(kind: .warning, message: "Updated 3 min ago", actionTitle: "Retry", action: {}))
        render(StatusBanner(kind: .progress, message: "Turas is starting up…"))
        render(VehicleMarker(mode: .train, route: "DART", bearing: 90))
        render(VehicleMarker(mode: .bus, route: "39A", bearing: nil))
        render(StopPin(name: "", showsLabel: false, count: 3))
        render(RouteStopDot(tint: Theme.luasRed))
    }
    /// A card's legs share a line while they fit whole, and take a line each
    /// (never a cut badge or time) when three legs or large text do not.
    func testJourneyLegsStackWhenTheLineDoesNotFit() {
        func height(legs: Int, _ size: DynamicTypeSize) -> CGFloat {
            let all = [JourneySamples.fourteen, JourneySamples.greenFromDundrum, JourneySamples.oneSixteen]
            let way = Journey.Way(id: "W", legs: Array(all.prefix(legs)), walks: Array(repeating: 120, count: legs - 1), walkToStart: 180)
            let rides = (0..<legs).map { (leg: Int) -> Ride in
                let depart: Double = 6 + 15 * Double(leg)
                return JourneySamples.ride("t\(leg)", departIn: depart, arriveIn: depart + 6, now: now)
            }
            let connection = ConnectionPlanner.Connection(wayId: "W", rides: rides, changes: [], leaveBy: now, ifMissed: nil, judged: true)
            let view = ConnectionLegs(connection: connection, way: way, now: now, showsLeave: false).dynamicTypeSize(size)
            let controller = UIHostingController(rootView: view)
            let fitted = controller.sizeThatFits(in: CGSize(width: 337, height: CGFloat.greatestFiniteMagnitude))
            XCTAssertLessThanOrEqual(fitted.width, 337.5, "\(legs) legs at \(size) stay inside the card")
            return fitted.height
        }
        XCTAssertLessThan(height(legs: 2, .large), 40, "one line")
        XCTAssertGreaterThan(height(legs: 3, .xxxLarge), 120, "a line per leg")
    }

    /// The card's states the UI stub does not reach, attached to look at:
    /// old times, an untracked bus, the last tram, nothing to catch, and a
    /// server from before journeys.
    func testJourneyCardStates() throws {
        typealias S = JourneySamples
        func leg(_ rides: [Ride], _ mode: TransportMode = .bus, age: TimeInterval = 0, supported: Bool = true) -> ConnectionPlanner.Leg {
            ConnectionPlanner.Leg(rides: rides, mode: mode, fetchedAt: now.addingTimeInterval(-age), isSupported: supported)
        }
        func trams(_ departs: Double...) -> [Ride] {
            departs.map { S.ride("G\($0)", departIn: $0, arriveIn: $0 + 15, now: now, arriveSource: .timetable, basis: .runTime) }
        }
        let live = S.ride("a", departIn: 6, arriveIn: 11, now: now)
        let ghost = S.ride("b", departIn: 6, arriveIn: 11, now: now, source: .timetable, untracked: true)
        let states: [(String, [ConnectionPlanner.Leg], [ConnectionPlanner.Leg])] = [
            ("old", [leg([live], age: 600), leg(trams(19, 26), .luas)], [leg([ghost]), leg(trams(20, 27), .luas)]),
            ("last-tram", [leg([live]), leg(trams(15), .luas)], [leg([S.ride("c", departIn: 1, arriveIn: 8, now: now)]), leg(trams(20), .luas)]),
            ("no-server", [leg([], supported: false), leg([], .luas)], [leg([S.ride("d", departIn: 6, arriveIn: 11, now: now, cancelled: true)]), leg(trams(20), .luas)]),
        ]
        for (name, a, b) in states {
            let plan = ConnectionPlanner.plan([
                ConnectionPlanner.Way(id: "A", legs: a, walks: [120], walkToStart: 180),
                ConnectionPlanner.Way(id: "B", legs: b, walks: [240], walkToStart: 180),
            ], now: now)
            let renderer = ImageRenderer(content: JourneyCard(journey: S.toStephensGreen, plan: plan, now: now).frame(width: 361).padding(16).background(Theme.surface))
            renderer.scale = 3
            let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage, name))
            attachment.name = "card-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    /// The journey view when the best is a bus nothing tracks (it says
    /// "best", without the tick) and the other way's bus is cancelled.
    func testJourneyViewWithAnUnsureBest() async throws {
        typealias S = JourneySamples
        let suite = "ComponentRenderTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FavouritesStore(defaults: defaults)
        store.save(S.toStephensGreen)
        let clock = ManualClock()
        let rides = FakeRideSource()
        let start = clock.now
        await rides.setResponse(S.response(S.fourteen, [S.ride("a", departIn: 6, arriveIn: 11, now: start, source: .timetable)]),
                                route: "14", from: S.ballinteer.id, to: S.dundrumBus.id)
        await rides.setResponse(S.response(S.greenFromDundrum, [S.ride("G", departIn: 21, arriveIn: 36, now: start, arriveSource: .timetable, basis: .runTime)]),
                                route: "Green", from: S.dundrum.id, to: S.stephensGreen.id)
        await rides.setResponse(S.response(S.oneSixteen, [S.ride("c", departIn: 9, arriveIn: 15, now: start, cancelled: true)]),
                                route: "116", from: S.ballinteer.id, to: S.balallyBus.id)
        let saved = SavedModel(store: store, stops: FakeStopSource(), routes: FakeFocusSource(), rides: rides, clock: clock.appClock)
        await saved.refresh()
        let plan = saved.plan(S.toStephensGreen, now: clock.now)
        XCTAssertEqual(plan.best?.isSure, false)

        let view = JourneyView(journey: S.toStephensGreen, saved: saved, onBack: {}, onSelectLeg: { _ in }, onUpdate: { _ in }, onDelete: {})
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 340)
        window.rootViewController = UIHostingController(rootView: view.background(Theme.surface))
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: image)
        attachment.name = "card-journey-unsure-best"
        attachment.lifetime = .keepAlways
        add(attachment)
        window.isHidden = true
    }

    func testTimelineEmptyMessageNamesTheRadius() {
        XCTAssertEqual(DepartureTimeline.emptyMessage(for: .bus), "Nothing leaving within 300 m in the next 90 min. Try another mode or move the map.")
        XCTAssertEqual(DepartureTimeline.emptyMessage(for: .luas), "Nothing leaving within 800 m in the next 90 min. Try another mode or move the map.")
        XCTAssertEqual(DepartureTimeline.emptyMessage(for: .train), "Nothing leaving within 800 m in the next 90 min. Try another mode or move the map.")
    }

    func testPanelsRender() async {
        let clock = ManualClock()
        let nearby = NearbyModel(source: FakeNearbySource(), clock: clock.appClock)
        render(DepartureTimeline(nearby: nearby, mode: .bus, onSelect: { _ in }, onRetry: {}))

        let centre = CLLocationCoordinate2D(latitude: 53.34, longitude: -6.26)
        let search = SearchModel(source: FakeSearchSource(), places: NoPlaceSearch(), clock: clock.appClock)
        render(SearchResultsView(search: search, mapCentre: centre, onSelectRouteThere: { _ in }, onSelectStop: { _ in }, onSelectRoute: { _ in }, onSelectPlace: { _ in }))

        let target = RouteFocusTarget(route: RouteRef(name: "39A", agencyId: "1"), mode: .bus, direction: 0, headsign: "Ongar", stop: nil)
        let store = StaticDataStore(source: EmptyStaticSource(), bundledStops: RouteStopService(stopsByRoute: [:]), cacheDirectory: nil, bundledRoutes: { [:] })
        let focus = RouteFocusModel(target: target, centre: centre, userLocation: nil,
                                    source: FakeFocusSource(), staticData: store, shapes: RouteShapeService(shapes: [:]), clock: clock.appClock, headsignLookup: [:])
        render(RouteFocusView(focus: focus, onBack: {}, onFlip: {}))
        let stop = StopModel(target: StopTarget(SampleData.collegeGreen, mode: .bus), userLocation: nil,
                             source: FakeStopSource(), clock: clock.appClock)
        render(StopView(stop: stop, onBack: {}, onSelect: { _ in }))
        render(RouteFocusView(focus: focus, onBack: {}, onFlip: {}, backLabel: "Back to stop"))
    }

    func testHomeViewRendersEveryScreen() async {
        let clock = ManualClock()
        let nearby = NearbyModel(source: FakeNearbySource(), clock: clock.appClock)
        let search = SearchModel(source: FakeSearchSource(), places: NoPlaceSearch(), clock: clock.appClock)
        let store = StaticDataStore(source: EmptyStaticSource(), bundledStops: RouteStopService(stopsByRoute: [:]), cacheDirectory: nil, bundledRoutes: { [:] })
        let favourites = FavouritesStore(defaults: UserDefaults(suiteName: "ComponentRenderTests-\(UUID().uuidString)")!)
        let saved = SavedModel(store: favourites, stops: FakeStopSource(), routes: FakeFocusSource(), rides: FakeRideSource(), clock: clock.appClock)
        let model = HomeModel(nearby: nearby, search: search, stations: StationStore(source: FakeStationSource()), saved: saved, location: RenderLocation(), makeFocus: { target, centre, userLocation in
            RouteFocusModel(target: target, centre: centre, userLocation: userLocation, source: FakeFocusSource(),
                            staticData: store, shapes: RouteShapeService(shapes: [:]), clock: clock.appClock, headsignLookup: [:])
        }, makeStop: { target, userLocation in
            StopModel(target: target, userLocation: userLocation, source: FakeStopSource(), clock: clock.appClock)
        })
        render(HomeView(model: model)) // timeline: marker, circle, pins

        // A stop reached by search: its highlighted pin is drawn (HomeModelTests cover mapPins).
        model.openStop(StopTarget(SampleData.taraStreet, mode: .train))
        await waitUntil { model.stop?.status == .loaded }
        render(HomeView(model: model)) // stop view

        model.openFocus(departure: model.stop!.departures[0])
        render(HomeView(model: model)) // focus over the stop view
        model.closeFocus()
        model.toggleSavedStop() // starred pin, "Saved · Undo"
        render(HomeView(model: model))
        model.closeStop()
        render(HomeView(model: model))

        model.selectTab(.saved) // the Saved list: a stop, no marker or circle
        render(HomeView(model: model))
        model.favourites.deleteStops(at: IndexSet(integer: 0))
        render(HomeView(model: model)) // empty
    }

    func testStopViewFooterHidesWhenTheBannerSpeaksForTheRows() {
        XCTAssertTrue(StopView.showsUpdatedFooter(for: .loaded))
        XCTAssertTrue(StopView.showsUpdatedFooter(for: .empty))
        XCTAssertTrue(StopView.showsUpdatedFooter(for: .starting))
        XCTAssertFalse(StopView.showsUpdatedFooter(for: .failed(message: "x")), "the banner already says \"Updated N min ago\"")
        XCTAssertFalse(StopView.showsUpdatedFooter(for: .gone), "no update time under \"no longer in the timetable\"")
    }

    func testStopSubtitleShowsModesAndDistanceFromCentre() {
        let centre = CLLocationCoordinate2D(latitude: 53.3400, longitude: -6.2600)
        let near = StopSearchResult(id: "a", name: "Dun Laoghaire SC", lat: 53.3409, lon: -6.2600, modes: [.bus])
        XCTAssertEqual(SearchResultsView.stopSubtitle(near, from: centre), "Bus · 100 m")
        let far = StopSearchResult(id: "b", name: "Dun Laoghaire SC", lat: 53.3500, lon: -6.2600, modes: [.bus, .luas])
        XCTAssertEqual(SearchResultsView.stopSubtitle(far, from: centre), "Bus · Luas · 1.1 km")
        let none = StopSearchResult(id: "c", name: "X", lat: 53.3409, lon: -6.2600, modes: [])
        XCTAssertEqual(SearchResultsView.stopSubtitle(none, from: centre), "100 m")
    }

    func testStopLabelSpeaksSeparatorsAndUnits() {
        let centre = CLLocationCoordinate2D(latitude: 53.3400, longitude: -6.2600)
        let near = StopSearchResult(id: "a", name: "Dun Laoghaire SC", lat: 53.3409, lon: -6.2600, modes: [.bus])
        XCTAssertEqual(SearchResultsView.stopLabel(near, from: centre), "Stop, Dun Laoghaire SC, Bus, 100 metres")
        let far = StopSearchResult(id: "b", name: "Dun Laoghaire SC", lat: 53.3500, lon: -6.2600, modes: [.bus, .luas])
        XCTAssertEqual(SearchResultsView.stopLabel(far, from: centre), "Stop, Dun Laoghaire SC, Bus, Luas, 1.1 kilometres")
    }

    func testRouteAndPlaceLabelsSpeakWhatTheRowsShow() {
        let route = RouteSearchResult(name: "39A", agencyId: "1", agencyName: "Dublin Bus", mode: .bus, headsignOutbound: "Ongar", headsignInbound: "UCD")
        XCTAssertEqual(SearchResultsView.routeLabel(route), "Route 39A, Dublin Bus, Ongar and UCD")
        let oneWay = RouteSearchResult(name: "118", agencyId: "1", agencyName: "Dublin Bus", mode: .bus, headsignInbound: "D'Olier Street")
        XCTAssertEqual(SearchResultsView.routeLabel(oneWay), "Route 118, Dublin Bus, D'Olier Street")
        XCTAssertEqual(SearchResultsView.placeLabel(PlaceResult(id: "a", name: "Tesco", subtitle: "Baggot Street, Dublin", lat: 53.3, lon: -6.2)),
                       "Place, Tesco, Baggot Street, Dublin", "which Tesco matters")
        XCTAssertEqual(SearchResultsView.placeLabel(PlaceResult(id: "b", name: "Howth", subtitle: nil, lat: 53.3, lon: -6.2)), "Place, Howth")
    }
}

private actor NoPlaceSearch: PlaceSearching {
    func searchPlaces(_ query: String) async throws -> [PlaceResult] { [] }
}

private actor EmptyStaticSource: StaticDataSource {
    func fetchRoutes(mode: TransportMode) async throws -> [TransitRoute] { [] }
    func fetchStops(route: String, agency: String?, direction: Int) async throws -> [RouteStop] { [] }
}

@MainActor
private final class RenderLocation: LocationProviding {
    var userLocation: CLLocationCoordinate2D? { nil }
    var authorizationStatus: CLAuthorizationStatus { .denied }
    var authorizationStatusPublisher: AnyPublisher<CLAuthorizationStatus, Never> { Just(.denied).eraseToAnyPublisher() }
    var userLocationPublisher: AnyPublisher<CLLocationCoordinate2D?, Never> { Just(nil).eraseToAnyPublisher() }
    func requestLocation() async -> CLLocationCoordinate2D? { nil }
}
