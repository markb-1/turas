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
    /// From a route that goes to a searched place: every destination of the
    /// trips that get there from `stop`. Empty: the headsign alone.
    var destinations: [String] = []
    /// A saved route that listed every trip when it was starred: the
    /// headsign does not narrow the times.
    var listsAll = false

    /// The destinations the times are narrowed to.
    var narrowedTo: [String] {
        if !destinations.isEmpty { return destinations }
        if listsAll { return [] }
        guard let headsign, !headsign.isEmpty else { return [] }
        return [headsign]
    }
}

/// One route, direction and stop: the line (bundled shape), the stops, the
/// live vehicles on that direction and the next arrivals at the stop,
/// refreshed every 30 s while open. Flipping the direction keeps the
/// user near the same place: the nearest stop in the other direction.
@MainActor
final class RouteFocusModel: ObservableObject {
    static let refreshInterval: Duration = .seconds(30)
    /// How much of the line the camera fits, in metres: the way the
    /// vehicles come to the stop, and a little past it.
    nonisolated static let leadInMetres: Double = 1200
    nonisolated static let runOnMetres: Double = 400
    /// The next vehicle coming is framed too when it is this close (along
    /// the line), so the user sees it approach.
    nonisolated static let approachMetres: Double = 5000
    /// A vehicle further than this from the line is on another road.
    nonisolated static let onLineMetres: Double = 100
    /// A stop this near the drawn line is on it (stops sit beside the road).
    nonisolated static let lineStopMetres: Double = 60

    let route: RouteRef
    let mode: TransportMode

    @Published private(set) var direction: Int
    @Published private(set) var headsign: String?
    @Published private(set) var stops: [RouteStop] = []
    /// The stops on the drawn line, for the map: a route's list can hold
    /// another branch's.
    @Published private(set) var lineStops: [RouteStop] = []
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
    private let openedAtStop: Bool
    /// For the walking time; HomeModel keeps it up to date.
    @Published var userLocation: CLLocationCoordinate2D?
    /// Where the camera should go, said as soon as there is a stop to show
    /// (after a load: opening, ⇄, or the retry that finds one), and once more
    /// when the first vehicles after it put the next one coming outside it.
    /// HomeModel decides whether the user's own moves win.
    var onRegion: ((MKCoordinateRegion) -> Void)?
    /// The last region said, until the first vehicles after a load answer.
    private var regionAwaitingVehicles: MKCoordinateRegion?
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
        self.openedAtStop = target.stop.map {
            GeoUtils.straightLineDistance(lat1: centre.latitude, lon1: centre.longitude, lat2: $0.lat, lon2: $0.lon) < 1
        } ?? false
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
    /// trips stay wherever they go: an older server (a rollback) can put
    /// other branches' times in one row, and the screen must
    /// not show fewer than the row did. All of them when none matches.
    func upcoming(now: Date) -> [StopArrival] {
        listed(now: now).arrivals
    }

    /// The upcoming arrivals, and the destinations they were narrowed to
    /// (empty when they were not). A route that goes to a searched place
    /// narrows them to the trips that get there, so a short run is not offered.
    private func listed(now: Date) -> (arrivals: [StopArrival], destinations: [String]) {
        let all = Upcoming.arrivals(arrivals, now: now)
        let destinations = target.narrowedTo
        guard requestedStop != nil, !destinations.isEmpty else { return (all, []) }
        let matching = Set(all.filter { arrival in
            guard let headsign = arrival.headsign, !headsign.isEmpty else { return true }
            return destinations.contains(headsign) // the server spells both the same
        }.map(\.id))
        guard !matching.isEmpty else { return (all, []) }
        return (all.filter { matching.contains($0.id) || target.rowTrips.contains($0.id) }, destinations)
    }

    /// What the header's star saves: this route, direction and stop, and the
    /// destinations the times are narrowed to (none after ⇄ or from a route
    /// search result, which list every trip). Nil until there is a stop.
    var savedRoute: SavedRouteStop? {
        guard let stop = highlightedStop else { return nil }
        let destinations = requestedStop != nil ? target.narrowedTo : []
        return SavedRouteStop(route: route, mode: mode, direction: direction, headsign: headsign,
                              stop: SavedPlace(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon),
                              destinations: destinations)
    }

    /// The stops after the open one, in order: where a journey's leg from
    /// here can end ("Then…").
    var stopsAfterHighlighted: [RouteStop] {
        guard let stop = highlightedStop, let index = stops.firstIndex(where: { $0.id == stop.id }) else { return [] }
        return Array(stops[(index + 1)...])
    }

    /// The first leg of a journey from here, waiting for where it ends: this
    /// route, direction and stop. A bus keeps the destinations its times are
    /// narrowed to; a Luas or train leg every destination (the server lists
    /// only trips that reach the stop chosen). Nil until there is a stop.
    var journeyStart: JourneyBuilderModel.PendingLeg? {
        guard let saved = savedRoute else { return nil }
        return JourneyBuilderModel.PendingLeg(route: route, mode: mode, direction: direction,
                                              destinations: mode == .bus ? saved.destinations : [], from: saved.stop)
    }

    /// The vehicles to draw, by the same rule as the times: opened from a
    /// row, those going to its destination (or not saying), and those on a
    /// listed trip; no Howth trains on a Malahide map. Every one when the
    /// times are not narrowed. The vehicle feed spells destinations its own
    /// way ("UCD Belfield"), so a name that is part of the other counts.
    func mapVehicles(now: Date) -> [Vehicle] {
        let (listed, destinations) = listed(now: now)
        guard !destinations.isEmpty else { return vehicles }
        let trips = Set(listed.map(\.id))
        return vehicles.filter { vehicle in
            guard let headsign = vehicle.headsign, !headsign.isEmpty else { return true }
            return trips.contains(vehicle.tripId) || destinations.contains { DestinationMatch(headsign, $0) != .different }
        }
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
    /// user's location is unknown); nil when opened at the stop itself (a
    /// saved route, a journey's leg, a stop view), where it is always 0.
    var distanceFromCentre: Int? {
        guard !openedAtStop, let stop = highlightedStop else { return nil }
        return Int(Self.distance(from: centre, to: stop).rounded())
    }

    /// The camera for this focus: the stop, the line leading to it and the
    /// next vehicle coming.
    var focusRegion: MKCoordinateRegion? {
        guard let stop = highlightedStop else { return nil }
        return Self.focusRegion(stop: stop, shape: shape, vehicles: mapVehicles(now: clock.now()))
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
        lineStops = Self.stops(routeStops, on: shape)
        isLoading = false
        regionAwaitingVehicles = focusRegion
        if let region = regionAwaitingVehicles {
            onRegion?(region)
        }
    }

    /// The stops within `lineStopMetres` of the line; all of them with no line.
    nonisolated static func stops(_ stops: [RouteStop], on shape: RouteShape?) -> [RouteStop] {
        guard let line = shape?.clCoordinates, !line.isEmpty else { return stops }
        return stops.filter { GeoUtils.distance(from: $0.coordinate, toLine: line) <= lineStopMetres }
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

    /// The share of the map's height the search field covers at the top.
    nonisolated static let searchFieldShare: Double = 0.26

    /// A region fitting the stop, the line from `leadInMetres` before it to
    /// `runOnMetres` after it, and the next vehicle coming along the line
    /// within `approachMetres`; padded, and raised so the search field does
    /// not cover the top of it. Just the stop (0.008° span) with no line.
    nonisolated static func focusRegion(stop: RouteStop, shape: RouteShape?, vehicles: [Vehicle]) -> MKCoordinateRegion {
        let line = shape?.clCoordinates ?? []
        guard let stopAt = GeoUtils.position(of: stop.coordinate, along: line) else {
            return MKCoordinateRegion(center: stop.coordinate, span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008))
        }
        var points = [stop.coordinate]
        // Every vertex in the window, and the line's ends at it: a long
        // straight segment can carry it from one vertex to the next.
        var along = 0.0
        let window = (stopAt.along - leadInMetres)...(stopAt.along + runOnMetres)
        for (a, b) in zip(line, line.dropFirst()) {
            let length = distance(from: a, to: b)
            for t in stride(from: 0.0, through: 1.0, by: 0.25) where window.contains(along + t * length) {
                points.append(CLLocationCoordinate2D(latitude: a.latitude + t * (b.latitude - a.latitude),
                                                     longitude: a.longitude + t * (b.longitude - a.longitude)))
            }
            along += length
        }
        if let next = nextVehicle(to: stopAt.along, on: line, of: vehicles) {
            points.append(next.coordinate)
        }
        let latitudes = points.map(\.latitude), longitudes = points.map(\.longitude)
        let (minLat, maxLat) = (latitudes.min() ?? stop.lat, latitudes.max() ?? stop.lat)
        let (minLon, maxLon) = (longitudes.min() ?? stop.lon, longitudes.max() ?? stop.lon)
        // The visible part is below the search field: 25% padding in it.
        let latitudeSpan = max(0.004, (maxLat - minLat) * 1.25 / (1 - searchFieldShare))
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2 + latitudeSpan * searchFieldShare / 2,
                                           longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: latitudeSpan, longitudeDelta: max(0.004, (maxLon - minLon) * 1.3))
        )
    }

    /// The vehicle on the line nearest before `stopAlong` (metres along it),
    /// within `approachMetres`.
    nonisolated static func nextVehicle(to stopAlong: Double, on line: [CLLocationCoordinate2D], of vehicles: [Vehicle]) -> Vehicle? {
        let coming = vehicles.compactMap { vehicle -> (vehicle: Vehicle, gap: Double)? in
            guard let at = GeoUtils.position(of: vehicle.coordinate, along: line), at.offset <= onLineMetres else { return nil }
            let gap = stopAlong - at.along
            return gap > 0 && gap <= approachMetres ? (vehicle, gap) : nil
        }
        return coming.min { $0.gap < $1.gap }?.vehicle
    }

    private nonisolated static func distance(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        GeoUtils.straightLineDistance(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude)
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
            frameTheNextVehicle()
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

    /// The first vehicles after a load: a new region if the next one coming
    /// is outside the one said.
    private func frameTheNextVehicle() {
        guard let said = regionAwaitingVehicles, let stop = highlightedStop, let region = focusRegion else { return }
        regionAwaitingVehicles = nil
        let line = shape?.clCoordinates ?? []
        guard let stopAt = GeoUtils.position(of: stop.coordinate, along: line),
              let next = Self.nextVehicle(to: stopAt.along, on: line, of: mapVehicles(now: clock.now())),
              !said.contains(next.coordinate) else { return }
        onRegion?(region)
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

private extension MKCoordinateRegion {
    func contains(_ point: CLLocationCoordinate2D) -> Bool {
        abs(point.latitude - center.latitude) <= span.latitudeDelta / 2
            && abs(point.longitude - center.longitude) <= span.longitudeDelta / 2
    }
}
