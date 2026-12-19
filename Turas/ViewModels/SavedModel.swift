import Combine
import CoreLocation
import Foundation
import os
import SwiftUI

/// The Saved tab's times: each saved stop's board (`/departures`) and each
/// saved route's arrivals at its stop (`/arrivals`, or the Luas forecast),
/// fetched when the tab shows and every 30 s while it shows and the app is in
/// the foreground. An item saved meanwhile is fetched at once. A failed
/// refresh keeps the last answers; a stop that left the timetable (404) is
/// marked gone and not asked again.
@MainActor
final class SavedModel: ObservableObject {
    /// A saved stop's last answer.
    struct Board: Equatable {
        var info: StopInfo?
        var departures: [NearbyDeparture]
        /// The server no longer knows the stop (404).
        var isGone: Bool
    }

    enum Status: Equatable {
        /// Nothing fetched yet.
        case loading
        case loaded
        /// The server is still loading its schedule (503); retried automatically.
        case starting
        /// The last refresh failed; the last answers stay.
        case failed(message: String)
    }

    static let refreshInterval: Duration = .seconds(30)

    let store: FavouritesStore

    @Published private(set) var boards: [String: Board] = [:]
    @Published private(set) var routeArrivals: [String: [StopArrival]] = [:]
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var status: Status = .loading
    /// Where the user is, while location is authorised (HomeModel keeps it current).
    @Published var userLocation: CLLocationCoordinate2D?

    private let stops: StopSource
    private let routes: FocusSource
    private let clock: AppClock
    private var refreshTask: Task<Void, Never>?
    private var generation = 0
    private var isShown = false
    private var isForeground = true
    private var cancellables: Set<AnyCancellable> = []

    private static let logger = Logger(subsystem: "com.turas", category: "SavedModel")

    init(store: FavouritesStore, stops: StopSource, routes: FocusSource, clock: AppClock = .system) {
        self.store = store
        self.stops = stops
        self.routes = routes
        self.clock = clock
        store.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        // An item saved while the tab shows (or put back by Undo) is fetched now.
        store.$saved
            .dropFirst()
            .sink { [weak self] list in
                Task { @MainActor [weak self] in self?.fetchMissing(in: list) }
            }
            .store(in: &cancellables)
    }

    /// The time rows are formatted against (the injected clock).
    func now() -> Date { clock.now() }

    func board(for stop: SavedStop) -> Board? { boards[stop.id] }

    func arrivals(for route: SavedRouteStop) -> [StopArrival] { routeArrivals[route.id] ?? [] }

    /// Whether a route has been answered for yet.
    func hasAnswer(for route: SavedRouteStop) -> Bool { routeArrivals[route.id] != nil }

    /// Straight-line metres from the user; nil without a location.
    func distanceMetres(to place: SavedPlace) -> Int? {
        guard let userLocation else { return nil }
        return Int(GeoUtils.straightLineDistance(lat1: userLocation.latitude, lon1: userLocation.longitude,
                                                 lat2: place.lat, lon2: place.lon).rounded())
    }

    // MARK: - Lifecycle

    /// The tab shows: fetch now and every 30 s.
    func show() {
        guard !isShown else { return }
        isShown = true
        startRefreshing()
    }

    /// The tab went (another tab, the stop view or route focus over it).
    func hide() {
        isShown = false
        generation += 1
        cancelRefreshing()
    }

    func scenePhaseChanged(to phase: ScenePhase) {
        switch phase {
        case .active:
            guard !isForeground else { return }
            isForeground = true
            startRefreshing()
        case .background:
            isForeground = false
            cancelRefreshing()
        default:
            break
        }
    }

    func retry() {
        startRefreshing()
    }

    private func cancelRefreshing() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// A refresh now, then one every 30 s, while shown and in the foreground.
    private func startRefreshing() {
        cancelRefreshing()
        guard isShown, isForeground else { return }
        generation += 1
        let clock = clock
        let interval = Self.refreshInterval
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    guard let self else { return }
                    await self.refresh()
                }
                guard (try? await clock.sleep(interval)) != nil else { return }
            }
        }
    }

    private func fetchMissing(in list: SavedList) {
        guard isShown, isForeground else { return }
        let stops = list.stops.filter { boards[$0.id] == nil }
        let routes = list.routes.filter { routeArrivals[$0.id] == nil }
        guard !stops.isEmpty || !routes.isEmpty else { return }
        Task { await fetch(stops: stops, routes: routes, isFullRefresh: false) }
    }

    // MARK: - Fetching

    /// Every saved item, except stops already gone.
    func refresh() async {
        let list = store.saved
        await fetch(stops: list.stops.filter { boards[$0.id]?.isGone != true }, routes: list.routes, isFullRefresh: true)
    }

    private enum Outcome: Sendable {
        case stop(id: String, Result<StopDepartures, Error>)
        case route(id: String, Result<[StopArrival], Error>)
    }

    /// Fetches the items at once, each shown as it lands. A full refresh
    /// that all succeeds dates the answers; any failure sets the status.
    private func fetch(stops savedStops: [SavedStop], routes savedRoutes: [SavedRouteStop], isFullRefresh: Bool) async {
        let generation = generation
        let (stops, routes) = (stops, routes)
        var failure: Error?
        await withTaskGroup(of: Outcome.self) { group in
            for saved in savedStops {
                let (id, ids) = (saved.id, saved.memberIds)
                group.addTask {
                    do { return .stop(id: id, .success(try await stops.fetchDepartures(stopIds: ids))) } catch { return .stop(id: id, .failure(error)) }
                }
            }
            for saved in savedRoutes {
                group.addTask {
                    do { return .route(id: saved.id, .success(try await Self.fetchArrivals(saved, from: routes))) } catch { return .route(id: saved.id, .failure(error)) }
                }
            }
            for await outcome in group {
                guard generation == self.generation else { continue }
                switch outcome {
                case .stop(let id, .success(let answer)):
                    boards[id] = Board(info: answer.stop, departures: answer.departures, isGone: false)
                case .stop(let id, .failure(let error)):
                    if case .httpError(statusCode: 404)? = error as? TurasServerError {
                        boards[id] = Board(info: boards[id]?.info, departures: [], isGone: true)
                    } else {
                        failure = failure ?? error
                    }
                case .route(let id, .success(let arrivals)):
                    routeArrivals[id] = arrivals
                case .route(_, .failure(let error)):
                    failure = failure ?? error
                }
            }
        }
        guard generation == self.generation else { return }
        guard let failure else {
            if isFullRefresh || lastUpdated == nil {
                lastUpdated = clock.now()
                status = .loaded
            }
            return
        }
        guard !ServerErrorText.isCancellation(failure) else { return }
        Self.logger.error("Saved refresh failed: \(failure.localizedDescription)")
        switch failure as? TurasServerError {
        case .httpError(statusCode: 503):
            status = .starting
        case .httpError(statusCode: 429):
            break // The next tick retries; the user never sees a rate limit.
        default:
            status = .failed(message: ServerErrorText.message(for: failure))
        }
    }

    private nonisolated static func fetchArrivals(_ saved: SavedRouteStop, from source: FocusSource) async throws -> [StopArrival] {
        if saved.mode == .luas {
            return try await source.fetchLuasArrivals(stopId: saved.stop.id, direction: saved.direction, routeName: saved.route.name)
        }
        return try await source.fetchArrivals(stopId: saved.stop.id, route: saved.route, direction: saved.direction)
    }
}
