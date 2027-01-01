import Combine
import CoreLocation
import Foundation
import os
import SwiftUI

/// The Saved tab's times: each saved stop's board (`/departures`), each
/// saved route's arrivals at its stop (`/arrivals`, or the Luas forecast) and
/// each journey leg's rides (`/rides`, once for a leg two ways share),
/// fetched when the tab shows and every 30 s while it shows and the app is in
/// the foreground, at most 4 requests at a time (the server allows a burst of
/// 20). Showing it again within 10 s of a refresh fetches only what is new.
/// An item saved meanwhile is fetched at once. Each item keeps its last
/// answer and its time: one that has not answered for 2 minutes is stale
/// and its times go, while the others stay current. The tab as a whole has
/// failed only when every item did. A stop that left the timetable (404) is
/// marked gone and not asked again, as is a journey leg (404).
///
/// The journey cards and view pair the legs (`plan(_:now:)`) on every tick
/// against `now()`; the tight changes of the last run are kept here.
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
    /// Requests in flight at once.
    nonisolated static let maxConcurrentRequests = 4
    /// Showing the tab again this soon after a refresh fetches only what is new.
    nonisolated static let showRefreshGap: TimeInterval = 10
    /// An item's times older than this are not shown (as route focus's vehicles).
    nonisolated static let maxAnswerAge: TimeInterval = 2 * 60

    let store: FavouritesStore

    @Published private(set) var boards: [String: Board] = [:]
    @Published private(set) var routeArrivals: [String: [StopArrival]] = [:]
    /// Each journey leg's last answer, by `Journey.Leg.key`.
    @Published private(set) var rides: [String: RidesResponse] = [:]
    /// Legs whose stops the server no longer knows (404).
    @Published private(set) var goneLegs: Set<String> = []
    /// Legs the server cannot answer for: it has no `/rides` (one from before
    /// journeys). Asked again on each refresh, so an update shows.
    @Published private(set) var unsupportedLegs: Set<String> = []
    /// When some item last answered in a full refresh.
    @Published private(set) var lastUpdated: Date?
    /// When each item (by ID) last answered.
    @Published private(set) var answeredAt: [String: Date] = [:]
    @Published private(set) var status: Status = .loading
    /// Where the user is, while location is authorised (HomeModel keeps it current).
    @Published var userLocation: CLLocationCoordinate2D?

    /// Refreshes in a row each leg has failed, while it has never answered.
    @Published private var legFailures: [String: Int] = [:]
    /// Failures before a leg that never answered says so (one may pass by the next refresh).
    nonisolated static let failuresToSay = 2

    private let stops: StopSource
    private let routes: FocusSource
    private let rideSource: RideSource
    private let clock: AppClock
    /// The tight changes each journey's last plan found (hysteresis). Not
    /// published: planning runs as the view draws.
    private var tightChanges: [String: Set<ConnectionPlanner.ChangeKey>] = [:]
    private var refreshTask: Task<Void, Never>?
    private var generation = 0
    /// When the last full refresh began.
    private var lastFullRefresh: Date?
    /// Items with a request in flight, so a save and a show do not both ask.
    private var inFlight: Set<String> = []
    private var isShown = false
    private var isForeground = true
    private var cancellables: Set<AnyCancellable> = []

    private static let logger = Logger(subsystem: "com.turas", category: "SavedModel")

    init(store: FavouritesStore, stops: StopSource, routes: FocusSource, rides: RideSource, clock: AppClock = .system) {
        self.store = store
        self.stops = stops
        self.routes = routes
        self.rideSource = rides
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

    /// The item has answered before, but not in the last 2 minutes: its times
    /// are too old to show. Never answered is loading, not stale.
    func isStale(_ stop: SavedStop, now: Date) -> Bool {
        guard boards[stop.id]?.isGone != true else { return false }
        return isStale(id: stop.id, now: now)
    }

    func isStale(_ route: SavedRouteStop, now: Date) -> Bool {
        isStale(id: route.id, now: now)
    }

    private func isStale(id: String, now: Date) -> Bool {
        guard let answered = answeredAt[id] else { return false }
        return now.timeIntervalSince(answered) > Self.maxAnswerAge
    }

    /// Straight-line metres from the user; nil without a location.
    func distanceMetres(to place: SavedPlace) -> Int? {
        guard let userLocation else { return nil }
        return Int(GeoUtils.straightLineDistance(lat1: userLocation.latitude, lon1: userLocation.longitude,
                                                 lat2: place.lat, lon2: place.lon).rounded())
    }

    // MARK: - Journeys

    /// A leg's last answer. One over 2 minutes old still pairs, times only
    /// (`WayPlan.staleSince`).
    func rides(for leg: Journey.Leg) -> RidesResponse? { rides[leg.key] }

    /// Pairs every way of the journey at `now`: the planner, fed with each
    /// leg's last answer and the walk to leg 1 (from the user when located
    /// within 2 km, else the way's own). Keeps the tight changes for the
    /// next run.
    func plan(_ journey: Journey, now: Date) -> ConnectionPlanner.Plan {
        let ways = journey.ways.map { way in
            ConnectionPlanner.Way(
                id: way.id,
                legs: way.legs.map(plannerLeg),
                walks: way.plannerWalks,
                walkToStart: ConnectionPlanner.startWalk(
                    metresFromUser: way.legs.first.flatMap { distanceMetres(to: $0.from) }.map(Double.init),
                    saved: way.walkToStart.map(TimeInterval.init)
                ),
                failingLegs: Set(way.legs.indices.filter { legFailures[way.legs[$0].key, default: 0] >= Self.failuresToSay })
            )
        }
        let plan = ConnectionPlanner.plan(ways, now: now, wasTight: tightChanges[journey.id] ?? [])
        tightChanges[journey.id] = plan.tight
        return plan
    }

    private func plannerLeg(_ leg: Journey.Leg) -> ConnectionPlanner.Leg? {
        if goneLegs.contains(leg.key) {
            return ConnectionPlanner.Leg(rides: [], served: false, mode: leg.mode, fetchedAt: answeredAt[leg.key] ?? clock.now())
        }
        if unsupportedLegs.contains(leg.key) {
            return ConnectionPlanner.Leg(rides: [], mode: leg.mode, fetchedAt: clock.now(), isSupported: false)
        }
        guard let answer = rides[leg.key], let answered = answeredAt[leg.key] else { return nil }
        return ConnectionPlanner.Leg(answer, fetchedAt: answered)
    }

    // MARK: - Lifecycle

    /// The tab shows: fetch now and every 30 s. Within 10 s of the last
    /// refresh, only what is new is fetched now, and the loop keeps its pace.
    func show() {
        guard !isShown else { return }
        isShown = true
        if let lastFullRefresh, isForeground {
            let elapsed = clock.now().timeIntervalSince(lastFullRefresh)
            if elapsed < Self.showRefreshGap {
                startRefreshing(after: max(0, Self.seconds(Self.refreshInterval) - elapsed))
                fetchMissing(in: store.saved)
                return
            }
        }
        startRefreshing()
    }

    private nonisolated static func seconds(_ duration: Duration) -> TimeInterval {
        TimeInterval(duration.components.seconds) + TimeInterval(duration.components.attoseconds) / 1e18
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

    /// A refresh now (or after `delay` seconds), then one every 30 s, while
    /// shown and in the foreground.
    private func startRefreshing(after delay: TimeInterval? = nil) {
        cancelRefreshing()
        guard isShown, isForeground else { return }
        generation += 1
        inFlight = []
        let clock = clock
        let interval = Self.refreshInterval
        refreshTask = Task { [weak self] in
            if let delay {
                guard (try? await clock.sleep(.milliseconds(Int(delay * 1000)))) != nil else { return }
            }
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
        let stops = list.stops.filter { boards[$0.id] == nil && !inFlight.contains($0.id) }
        let routes = list.routes.filter { routeArrivals[$0.id] == nil && !inFlight.contains($0.id) }
        let legs = list.journeyLegs.filter { rides[$0.key] == nil && !goneLegs.contains($0.key) && !unsupportedLegs.contains($0.key) && !inFlight.contains($0.key) }
        guard !stops.isEmpty || !routes.isEmpty || !legs.isEmpty else { return }
        // Marked now, before the task runs: a save and a show can both ask.
        inFlight.formUnion(stops.map(\.id) + routes.map(\.id) + legs.map(\.key))
        Task { await fetch(stops: stops, routes: routes, legs: legs, isFullRefresh: false) }
    }

    // MARK: - Fetching

    /// Every saved item, except stops already gone.
    func refresh() async {
        lastFullRefresh = clock.now()
        let list = store.saved
        await fetch(stops: list.stops.filter { boards[$0.id]?.isGone != true }, routes: list.routes,
                    legs: list.journeyLegs.filter { !goneLegs.contains($0.key) }, isFullRefresh: true)
    }

    private enum Outcome: Sendable {
        case stop(id: String, Result<StopDepartures, Error>)
        case route(id: String, Result<[StopArrival], Error>)
        case leg(key: String, Result<RidesResponse, Error>)
    }

    /// Fetches the items, at most `maxConcurrentRequests` at a time, each
    /// shown as it lands. A full refresh in which any item answered dates the
    /// tab; only when every item failed does the tab say so.
    private func fetch(stops savedStops: [SavedStop], routes savedRoutes: [SavedRouteStop], legs: [Journey.Leg] = [],
                       isFullRefresh: Bool) async {
        let generation = generation
        let (stops, routes, rideSource) = (stops, routes, rideSource)
        var work: [@Sendable () async -> Outcome] = []
        for saved in savedStops {
            let (id, ids) = (saved.id, saved.memberIds)
            work.append {
                do { return .stop(id: id, .success(try await stops.fetchDepartures(stopIds: ids))) } catch { return .stop(id: id, .failure(error)) }
            }
        }
        for saved in savedRoutes {
            work.append {
                do { return .route(id: saved.id, .success(try await Self.fetchArrivals(saved, from: routes))) } catch { return .route(id: saved.id, .failure(error)) }
            }
        }
        for leg in legs {
            work.append {
                do {
                    return .leg(key: leg.key, .success(try await rideSource.fetchRides(route: leg.route, direction: leg.direction,
                                                                                       from: leg.from.id, to: leg.to.id)))
                } catch {
                    return .leg(key: leg.key, .failure(error))
                }
            }
        }
        let ids = savedStops.map(\.id) + savedRoutes.map(\.id) + legs.map(\.key)
        inFlight.formUnion(ids)
        defer {
            if generation == self.generation { inFlight.subtract(ids) }
        }
        var answered = 0
        var failures: [Error] = []
        await withTaskGroup(of: Outcome.self) { group in
            var pending = work[...]
            for _ in 0..<Self.maxConcurrentRequests {
                guard let next = pending.popFirst() else { break }
                group.addTask(operation: next)
            }
            for await outcome in group {
                if let next = pending.popFirst() {
                    group.addTask(operation: next)
                }
                guard generation == self.generation else { continue }
                let now = clock.now()
                switch outcome {
                case .stop(let id, .success(let answer)):
                    boards[id] = Board(info: answer.stop, departures: answer.departures, isGone: false)
                    answeredAt[id] = now
                    answered += 1
                case .stop(let id, .failure(let error)):
                    if case .httpError(statusCode: 404)? = error as? TurasServerError {
                        boards[id] = Board(info: boards[id]?.info, departures: [], isGone: true)
                        answered += 1
                    } else {
                        failures.append(error)
                    }
                case .route(let id, .success(let arrivals)):
                    routeArrivals[id] = arrivals
                    answeredAt[id] = now
                    answered += 1
                case .route(_, .failure(let error)):
                    failures.append(error)
                case .leg(let key, .success(let answer)):
                    rides[key] = answer
                    unsupportedLegs.remove(key)
                    legFailures[key] = nil
                    answeredAt[key] = now
                    answered += 1
                case .leg(let key, .failure(TurasServerError.needsServerUpdate)):
                    unsupportedLegs.insert(key)
                    answered += 1
                case .leg(let key, .failure(let error)):
                    if case .httpError(statusCode: 404)? = error as? TurasServerError {
                        goneLegs.insert(key)
                        rides[key] = nil
                        answeredAt[key] = now
                        answered += 1
                    } else {
                        failures.append(error)
                        if rides[key] == nil, !ServerErrorText.isCancellation(error) { legFailures[key, default: 0] += 1 }
                    }
                }
            }
        }
        guard generation == self.generation else { return }
        guard let failure = failures.first, answered == 0 else {
            if isFullRefresh || lastUpdated == nil {
                lastUpdated = clock.now()
                status = .loaded
            }
            return
        }
        // Every item failed. A new item failing alone says nothing about the tab.
        guard isFullRefresh || lastUpdated == nil, !ServerErrorText.isCancellation(failure) else { return }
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
