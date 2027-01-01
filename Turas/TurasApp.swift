import SwiftUI

/// App entry point.
///
/// Services are created once here and passed down (simple dependency
/// injection, no frameworks). A build without server settings shows
/// ServerNotConfiguredView instead of the map (Debug builds stop earlier,
/// in Config).
@main
@MainActor
struct TurasApp: App {
    private let dependencies: AppDependencies?

    init() {
        dependencies = Config.server.map { AppDependencies(config: $0) }
    }

    var body: some Scene {
        WindowGroup {
            if let dependencies {
                HomeRoot(dependencies: dependencies)
            } else {
                ServerNotConfiguredView()
            }
        }
    }
}

/// Owns the HomeModel for the app's lifetime (a StateObject must live in a
/// view, not in the App).
private struct HomeRoot: View {
    @StateObject private var model: HomeModel

    init(dependencies: AppDependencies) {
        _model = StateObject(wrappedValue: dependencies.makeHomeModel())
    }

    var body: some View {
        #if DEBUG
        HomeView(model: model)
            .preferredColorScheme(AppDependencies.uiTestColorScheme(ProcessInfo.processInfo.environment))
        #else
        HomeView(model: model)
        #endif
    }
}

/// Long-lived services shared by the whole app.
@MainActor
final class AppDependencies {
    let serverService: TurasServerService
    let locationService: LocationService
    let routeShapeService: RouteShapeService
    let routeStopService: RouteStopService
    let staticData: StaticDataStore
    let favourites: FavouritesStore
    let placeSearch: PlaceSearching
    /// Learnt from the server's responses; `clock` applies it.
    let clockOffset: ServerClockOffset
    /// The models' clock: the device clock corrected by the server's.
    let clock: AppClock

    init(config: ServerConfig, environment: [String: String] = ProcessInfo.processInfo.environment) {
        var session: URLSession?
        var placeSearch: PlaceSearching = MapKitPlaceSearch()
        #if DEBUG
        if Self.isUITestStub(environment) {
            session = UITestStubServer.session()
            placeSearch = UITestStubPlaceSearch()
        }
        #endif
        let clockOffset = ServerClockOffset()
        let serverService = TurasServerService(config: config, session: session, clockOffset: clockOffset)
        let routeStopService = RouteStopService()
        self.serverService = serverService
        self.clockOffset = clockOffset
        self.clock = .corrected(by: clockOffset)
        self.placeSearch = placeSearch
        self.locationService = LocationService()
        self.routeShapeService = RouteShapeService()
        self.routeStopService = routeStopService
        self.staticData = StaticDataStore(
            source: serverService,
            bundledStops: routeStopService,
            cacheDirectory: Self.staticDataCacheDirectory(environment: environment)
        )
        self.favourites = FavouritesStore(defaults: Self.favouritesDefaults(environment: environment))
        #if DEBUG
        if Self.isUITestStub(environment), environment["TURAS_UITEST_JOURNEYS"] == "1" {
            favourites.save(UITestStubServer.journey)
        }
        #endif
    }

    /// Where the saved items and last tab live. A UI-test stub run uses its
    /// own suite, emptied at launch unless `TURAS_UITEST_KEEP_SAVED=1` (a
    /// relaunch that checks what was remembered), so every test starts from
    /// nothing saved on the Bus tab (`TURAS_UITEST_JOURNEYS=1`: but the stub's
    /// journey).
    static func favouritesDefaults(environment: [String: String]) -> UserDefaults {
        #if DEBUG
        if isUITestStub(environment), let defaults = UserDefaults(suiteName: uiTestDefaultsSuite) {
            if environment["TURAS_UITEST_KEEP_SAVED"] != "1" {
                defaults.removePersistentDomain(forName: uiTestDefaultsSuite)
            }
            return defaults
        }
        #endif
        return .standard
    }

    #if DEBUG
    nonisolated static let uiTestDefaultsSuite = "com.turas.uitest"
    #endif

    /// Where StaticDataStore caches routes and stops. A UI-test stub run
    /// keeps them in memory only: canned answers on disk would outlive the
    /// run by 7 days and show up in later live runs.
    nonisolated static func staticDataCacheDirectory(environment: [String: String]) -> URL? {
        #if DEBUG
        if isUITestStub(environment) { return nil }
        #endif
        return StaticDataStore.defaultCacheDirectory()
    }

    #if DEBUG
    /// Launched by the UI tests against the in-app stub server.
    nonisolated static func isUITestStub(_ environment: [String: String]) -> Bool {
        environment["TURAS_UITEST_STUB"] == "1"
    }

    /// The appearance a stub run asks for (`TURAS_UITEST_APPEARANCE=light` or
    /// `dark`); nil follows the device. Simulators do not always honour the
    /// device setting, so the UI tests do not rely on it.
    nonisolated static func uiTestColorScheme(_ environment: [String: String]) -> ColorScheme? {
        guard isUITestStub(environment) else { return nil }
        switch environment["TURAS_UITEST_APPEARANCE"] {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
    #endif

    /// How long "Saved · Undo" stays. `TURAS_UITEST_HOLD_NOTE=1` keeps it a
    /// minute in a stub run: a slow CI machine can take over 4 s to look.
    nonisolated static func saveNoteDuration(environment: [String: String]) -> Duration {
        #if DEBUG
        if isUITestStub(environment), environment["TURAS_UITEST_HOLD_NOTE"] == "1" { return .seconds(60) }
        #endif
        return HomeModel.saveNoteDuration
    }

    /// The home screen's models, wired to the live services.
    func makeHomeModel() -> HomeModel {
        let clock = clock
        let nearby = NearbyModel(source: serverService, clock: clock)
        let search = SearchModel(source: serverService, places: placeSearch)
        let stations = StationStore(source: serverService)
        let saved = SavedModel(store: favourites, stops: serverService, routes: serverService, rides: serverService, clock: clock)
        let serverService = serverService
        let staticData = staticData
        let routeShapeService = routeShapeService
        // Decode the bundled shapes and stops off the main thread now, so the
        // first route focus does not hitch. HomeModel refreshes stale route
        // lists at launch and whenever the app becomes active.
        Task.detached(priority: .utility) { [routeShapeService, routeStopService] in
            await routeShapeService.preload()
            await routeStopService.preload()
        }
        let refreshRoutes: HomeModel.RouteRefresh = {
            await staticData.refreshRoutesIfStale()
        }
        return HomeModel(nearby: nearby, search: search, stations: stations, saved: saved, location: locationService, clock: clock,
                         saveNoteDuration: Self.saveNoteDuration(environment: ProcessInfo.processInfo.environment), refreshRoutes: refreshRoutes, makeFocus: { target, centre, userLocation in
            RouteFocusModel(
                target: target, centre: centre, userLocation: userLocation,
                source: serverService, staticData: staticData, shapes: routeShapeService, clock: clock
            )
        }, makeStop: { target, userLocation in
            StopModel(target: target, userLocation: userLocation, source: serverService, clock: clock)
        }, makeJourney: { journey in
            JourneyModel(journey: journey, shapes: routeShapeService, source: serverService, clock: clock)
        }, makeBuilder: { [favourites] start, stopsAfter in
            JourneyBuilderModel(start: start, stopsAfter: stopsAfter, nearby: serverService,
                                loadStops: { route, direction in await staticData.stops(for: route, direction: direction) },
                                stations: stations, store: favourites)
        })
    }
}
