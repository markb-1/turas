import CoreLocation
import Foundation
import MapKit
import os
import SwiftUI

/// A stop to highlight in route focus: from a timeline pin, a route stop or
/// the map centre's nearest stop.
struct FocusStop: Hashable, Sendable {
    let id: String
    let name: String
    let lat: Double
    let lon: Double

    init(id: String, name: String, lat: Double, lon: Double) {
        self.id = id
        self.name = name
        self.lat = lat
        self.lon = lon
    }

    init(_ stop: DepartureStop) {
        self.init(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon)
    }

    init(_ stop: RouteStop) {
        self.init(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon)
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    /// As a route stop (no sequence or offset known).
    var routeStop: RouteStop {
        RouteStop(id: id, name: name, lat: lat, lon: lon, seq: 0, t: 0)
    }
}

/// What route focus was opened for.
struct RouteFocusTarget: Hashable, Sendable {
    let route: RouteRef
    let mode: TransportMode
    let direction: Int
    /// Known from the timeline row or the search result; nil asks the
    /// route list and the bundled lookup.
    let headsign: String?
    /// The stop to highlight; nil (from a route search result) means the
    /// stop on the route nearest the map centre.
    let stop: FocusStop?
    /// The trips whose times the opened row showed; empty from search.
    var rowTrips: Set<String> = []
}

/// One route, direction and stop: the line (bundled shape), the stops, the
/// live vehicles on that direction and the next arrivals at the stop,
/// refreshed every 30 s while open. Flipping the direction keeps the
/// user near the same place: the nearest stop in the other direction.
@MainActor
final class RouteFocusModel: ObservableObject {
    static let refreshInterval: Duration = .seconds(30)
    /// How much of the line around the stop the camera fits, in metres.
    nonisolated static let focusRadius: Double = 800

    let route: RouteRef
    let mode: TransportMode

    @Published private(set) var direction: Int
    @Published private(set) var headsign: String?
    @Published private(set) var stops: [RouteStop] = []
    @Published private(set) var shape: RouteShape?
    @Published private(set) var highlightedStop: RouteStop?
    @Published private(set) var vehicles: [Vehicle] = []
    @Published private(set) var arrivals: [StopArrival] = []
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isLoading = true
    /// False for a route the server lists in this direction only.
    @Published private(set) var canFlip = true

    private let source: FocusSource
    private let staticData: StaticDataStore
    private let shapes: RouteShapeService
    private let clock: AppClock
    private let headsignLookup: [String: String]
    private let centre: CLLocationCoordinate2D
    /// For the walking time; HomeModel keeps it up to date.
    @Published var userLocation: CLLocationCoordinate2D?
    /// Called once, as soon as there is a stop to show (and its line):
    /// after the first load, or the retry that finds one.
    var onStopFound: (() -> Void)?
    private let target: RouteFocusTarget
    private var requestedStop: FocusStop?
    /// Where the user was before a flip; nil until then.
    private var flippedFrom: CLLocationCoordinate2D?
    /// Why there are no stops, when the server did not answer.
    private var stopsFailure: Error?
    /// A rate limit since the last good answer, said only when there are no
    /// times to show.
    @Published private var rateLimitMessage: String?
    private var refreshTask: Task<Void, Never>?
    private var generation = 0
    /// Between `start()` and `stop()`.
    private var isStarted = false
    /// `stop()` was called; a later `start()` does nothing (focus can close
    /// before the task that starts it runs).
    private var isStopped = false
    /// The scene is in the foreground.
    private var isForeground = true

    private static let logger = Logger(subsystem: "com.turas", category: "RouteFocusModel")

    init(
        target: RouteFocusTarget,
        centre: CLLocationCoordinate2D,
        userLocation: CLLocationCoordinate2D?,
        source: FocusSource,
        staticData: StaticDataStore,
        shapes: RouteShapeService,
        clock: AppClock = .system,
        headsignLookup: [String: String] = BundleLoader.loadStringLookup(resource: "headsign_lookup")
    ) {
        self.target = target
        self.route = target.route
        self.mode = target.mode
        self.direction = target.direction
        self.headsign = target.headsign
        self.requestedStop = target.stop
        self.centre = centre
        self.userLocation = userLocation
        self.source = source
        self.staticData = staticData
        self.shapes = shapes
        self.clock = clock
        self.headsignLookup = headsignLookup
    }

    /// The time arrivals are formatted against (the injected clock).
    func now() -> Date { clock.now() }

    /// How long the last vehicles stay on the map while their fetches fail:
    /// after that a bus is streets away from where it is drawn.
    nonisolated static let maxVehicleAge: TimeInterval = 2 * 60
    private var vehiclesUpdated: Date?

    /// The longest walk worth naming; further away the distance says more.
    nonisolated static let maxWalkingMinutes = 60

    /// Metres from the user's location to the highlighted stop.
    var distanceFromUser: Double? {
        guard let userLocation, let stop = highlightedStop else { return nil }
        return Self.distance(from: userLocation, to: stop)
    }

    /// Minutes to walk from the user's location to the highlighted stop;
    /// nil when nobody would.
    var walkingMinutes: Int? {
        guard let metres = distanceFromUser else { return nil }
        let minutes = GeoUtils.walkingMinutes(metres: metres)
        return minutes <= Self.maxWalkingMinutes ? minutes : nil
    }

    /// "To Ongar": the headsign, else the route's last stop.
    var title: String {
        if let headsign, !headsign.isEmpty { return "To \(headsign)" }
        return isLoading ? "Loading route…" : NearbyDeparture.unknownDestination
    }

    /// "Dame Street · 4 min walk", or with the distance from the user (too
    /// far to walk) or from the map centre (no location).
    var stopLine: String {
        guard let stop = highlightedStop else {
            if isLoading { return "Finding a stop…" }
            return stopsFailure == nil ? "No stops found for this route" : "Couldn't load the stops"
        }
        if let walkingMinutes {
            return "\(stop.name) · \(DepartureFormatting.walkText(minutes: walkingMinutes))"
        }
        if let metres = distanceFromUser.map({ Int($0.rounded()) }) ?? distanceFromCentre {
            return "\(stop.name) · \(DepartureFormatting.distanceText(metres: metres))"
        }
        return stop.name
    }

    /// The arrivals to list, without the departed ones. Opened from a row
    /// and not flipped, only those to the row's destination (or with none
    /// given), so another branch cannot push them off the list. The row's own
    /// trips stay wherever they go: a server that does not split rows by
    /// destination can put other branches' times in one, and the screen must
    /// not show fewer than the row did. All of them when none matches.
    func upcoming(now: Date) -> [StopArrival] {
        let all = Upcoming.arrivals(arrivals, now: now)
        guard requestedStop != nil, let destination = target.headsign, !destination.isEmpty else { return all }
        let matching = Set(all.filter { arrival in
            guard let headsign = arrival.headsign, !headsign.isEmpty else { return true }
            return DestinationMatch(headsign, destination) == .same
        }.map(\.id))
        guard !matching.isEmpty else { return all }
        return all.filter { matching.contains($0.id) || target.rowTrips.contains($0.id) }
    }

    /// What the panel says in place of times when none is left to show.
    enum EmptyState: Equatable {
        case loading
        /// The server answered: nothing is coming at this stop.
        case noTimes
        /// The server answered: the route has no stops this way (the header says so).
        case noStops
        case failed(String)
    }

    /// How old the last good answer may be and still say what is coming: one
    /// missed refresh. Older (back from the background), the next is due.
    nonisolated static let maxAnswerAge: TimeInterval = 60

    func emptyState(now: Date) -> EmptyState {
        if isLoading { return .loading }
        if let message = errorMessage ?? rateLimitMessage { return .failed(message) }
        guard let lastUpdated, now.timeIntervalSince(lastUpdated) <= Self.maxAnswerAge else { return .loading }
        return highlightedStop == nil ? .noStops : .noTimes
    }

    /// Metres from the map centre to the highlighted stop (shown when the
    /// user's location is unknown).
    var distanceFromCentre: Int? {
        guard let stop = highlightedStop else { return nil }
        return Int(Self.distance(from: centre, to: stop).rounded())
    }

    /// The camera for this focus: the stop and the nearby part of the line.
    var focusRegion: MKCoordinateRegion? {
        guard let stop = highlightedStop else { return nil }
        return Self.focusRegion(stop: stop, shape: shape)
    }

    // MARK: - Lifecycle

    /// Loads the stops and shape, picks the stop and fetches; returns once
    /// the first answer is in, leaving a 30 s refresh running.
    func start() async {
        guard !isStopped else { return }
        isStarted = true
        await load()
        await fetch()
        startRefreshing(immediately: false)
    }

    func stop() {
        isStopped = true
        isStarted = false
        refreshTask?.cancel()
        refreshTask = nil
    }

    func scenePhaseChanged(to phase: ScenePhase) {
        switch phase {
        case .active:
            guard !isForeground else { return }
            isForeground = true
            // Back from the background: fetch now, not 30 s later.
            startRefreshing(immediately: true)
        case .background:
            isForeground = false
            refreshTask?.cancel()
            refreshTask = nil
        default:
            break
        }
    }

    /// The ⇄ button: the other direction, at the stop nearest to the
    /// current one. The old direction's times and vehicles go at once: they
    /// must never show under the new destination.
    func flipDirection() async {
        guard canFlip else { return }
        refreshTask?.cancel()
        refreshTask = nil
        flippedFrom = highlightedStop?.coordinate ?? flippedFrom
        direction = 1 - direction
        headsign = direction == target.direction ? target.headsign : nil
        requestedStop = nil
        arrivals = []
        vehicles = []
        lastUpdated = nil
        errorMessage = nil
        rateLimitMessage = nil
        await load()
        await fetch()
        startRefreshing(immediately: false)
    }

    // MARK: - Loading

    private func load() async {
        isLoading = true
        generation += 1
        let generation = generation
        let (staticData, shapes, route, mode) = (staticData, shapes, route, mode)
        // Never waits on the network.
        let listed = await staticData.routes(for: mode).first { $0.name == route.name && $0.agencyId == route.agencyId }
        guard generation == self.generation else { return }
        followListedDirections(listed?.directions ?? [])
        let direction = direction
        async let loadedStops = staticData.loadStops(for: route, direction: direction)
        async let loadedShapes = shapes.shapes(for: route.name)
        let ((routeStops, failure), routeShapes) = await (loadedStops, loadedShapes)
        guard generation == self.generation else { return }

        stopsFailure = failure
        stops = routeStops
        highlightedStop = Self.pickStop(requested: requestedStop, in: routeStops, nearestTo: flippedFrom ?? centre)
        if headsign == nil {
            headsign = listed?.headsign(for: direction) ?? headsignLookup["\(route.name)_\(direction)"] ?? routeStops.last?.name
        }
        shape = routeShapes.line(direction: direction, to: headsign, passing: highlightedStop?.coordinate)
        isLoading = false
        if highlightedStop != nil {
            onStopFound?()
            onStopFound = nil
        }
    }

    /// A one-way route (77X, 126B, ...) opens in the direction it runs and
    /// cannot be flipped. A search result always asks for outbound; a row's
    /// own direction comes from the server's departures, which are newer than
    /// the list, so it is never overruled, and stays reachable after a flip.
    private func followListedDirections(_ directions: [Int]) {
        guard directions.count == 1, let only = directions.first else { return }
        guard target.stop == nil else {
            canFlip = target.direction != only
            return
        }
        if direction != only {
            direction = only
            headsign = nil
        }
        canFlip = false
    }

    /// The stop to highlight: the requested stop when the list has it, else
    /// the requested stop itself (the timeline's pin is newer than a bundled
    /// stop list), else the stop nearest to `point`.
    nonisolated static func pickStop(requested: FocusStop?, in stops: [RouteStop], nearestTo point: CLLocationCoordinate2D) -> RouteStop? {
        if let requested {
            return stops.first { $0.id == requested.id } ?? requested.routeStop
        }
        return stops.min { distance(from: point, to: $0) < distance(from: point, to: $1) }
    }

    private nonisolated static func distance(from point: CLLocationCoordinate2D, to stop: RouteStop) -> Double {
        GeoUtils.straightLineDistance(lat1: point.latitude, lon1: point.longitude, lat2: stop.lat, lon2: stop.lon)
    }

    /// A region fitting the stop and the shape points within `focusRadius`
    /// of it, padded 30%; just the stop (0.008° span) when there is no line.
    nonisolated static func focusRegion(stop: RouteStop, shape: RouteShape?) -> MKCoordinateRegion {
        let near = (shape?.clCoordinates ?? []).filter { distance(from: $0, to: stop) <= focusRadius }
        guard !near.isEmpty else {
            return MKCoordinateRegion(center: stop.coordinate, span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008))
        }
        let points = near + [stop.coordinate]
        let latitudes = points.map(\.latitude), longitudes = points.map(\.longitude)
        let (minLat, maxLat) = (latitudes.min() ?? stop.lat, latitudes.max() ?? stop.lat)
        let (minLon, maxLon) = (longitudes.min() ?? stop.lon, longitudes.max() ?? stop.lon)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(
                latitudeDelta: max(0.005, (maxLat - minLat) * 1.3),
                longitudeDelta: max(0.005, (maxLon - minLon) * 1.3)
            )
        )
    }

    // MARK: - Refreshing

    /// Runs the 30 s refresh loop: refreshing first when `immediately`,
    /// else sleeping first (the caller has just refreshed).
    private func startRefreshing(immediately: Bool) {
        refreshTask?.cancel()
        refreshTask = nil
        guard isStarted, isForeground else { return }
        let clock = clock
        let interval = Self.refreshInterval
        // Weak, and strong only for one refresh: a model nobody holds ends
        // the loop at its next tick instead of being kept alive by it.
        refreshTask = Task { [weak self] in
            if !immediately {
                guard (try? await clock.sleep(interval)) != nil else { return }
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

    /// One refresh: the stops again if there are none yet, then the vehicles
    /// and arrivals. Does nothing while the stops are loading (the stop may
    /// be stale).
    func refresh() async {
        guard !isLoading else { return }
        if highlightedStop == nil {
            await load()
        }
        await fetch()
    }

    /// Fetches the vehicles on this direction and the arrivals at the
    /// highlighted stop, each shown as soon as it lands.
    private func fetch() async {
        guard !isLoading else { return }
        let generation = generation
        async let vehicles: Void = updateVehicles(generation: generation)
        async let arrivals: Void = updateArrivals(generation: generation)
        _ = await (vehicles, arrivals)
    }

    /// A failure only keeps the last vehicles for `maxVehicleAge`: the times
    /// are what the panel is for.
    private func updateVehicles(generation: Int) async {
        do {
            let found = try await Self.fetchVehicles(source: source, route: route, mode: mode, direction: direction)
            guard generation == self.generation else { return }
            vehicles = found
            vehiclesUpdated = clock.now()
        } catch {
            guard generation == self.generation else { return }
            if !ServerErrorText.isCancellation(error) {
                Self.logger.error("Focus vehicles failed: \(error.localizedDescription)")
            }
            if let vehiclesUpdated, clock.now().timeIntervalSince(vehiclesUpdated) > Self.maxVehicleAge {
                vehicles = []
            }
        }
    }

    /// A failure keeps the last times and sets a message; a 429's shows only
    /// when there are no times, since the next tick retries.
    private func updateArrivals(generation: Int) async {
        do {
            if highlightedStop == nil, let stopsFailure { throw stopsFailure }
            let found = try await Self.fetchArrivals(source: source, route: route, mode: mode, direction: direction, stop: highlightedStop)
            guard generation == self.generation else { return }
            arrivals = found
            lastUpdated = clock.now()
            errorMessage = nil
            rateLimitMessage = nil
        } catch {
            guard generation == self.generation, !ServerErrorText.isCancellation(error) else { return }
            Self.logger.error("Focus refresh failed: \(error.localizedDescription)")
            if case .httpError(statusCode: 429)? = error as? TurasServerError {
                rateLimitMessage = ServerErrorText.message(for: error)
            } else {
                errorMessage = ServerErrorText.message(for: error)
            }
        }
    }

    /// The route's vehicles on `direction`. The Luas has no live positions
    /// in TFI's feed, so it is not asked.
    private nonisolated static func fetchVehicles(
        source: FocusSource, route: RouteRef, mode: TransportMode, direction: Int
    ) async throws -> [Vehicle] {
        guard mode != .luas else { return [] }
        return try await source.fetchVehicles(mode: mode).filter {
            route.matches(routeId: $0.routeId, agencyId: $0.agencyId) && $0.direction == direction
        }
    }

    private nonisolated static func fetchArrivals(
        source: FocusSource, route: RouteRef, mode: TransportMode, direction: Int, stop: RouteStop?
    ) async throws -> [StopArrival] {
        guard let stop else { return [] }
        if mode == .luas {
            return try await source.fetchLuasArrivals(stopId: stop.id, direction: direction, routeName: route.name)
        }
        return try await source.fetchArrivals(stopId: stop.id, route: route, direction: direction)
    }
}
