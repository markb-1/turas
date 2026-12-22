import CoreLocation
import Foundation
import MapKit
import os
import SwiftUI

/// The journey view's map: each leg's bundled line from where it is
/// boarded to where it is left, the stops at the ends, and leg 1's vehicle
/// for the planned trips (by `trip_id` on `/vehicles`, every 30 s). The
/// times come from `SavedModel`, which keeps polling under the view.
@MainActor
final class JourneyModel: ObservableObject {
    /// One leg's part of its route's line.
    struct LegLine: Identifiable {
        let id: String
        let mode: TransportMode
        let route: String
        let coordinates: [CLLocationCoordinate2D]
    }

    static let refreshInterval: Duration = .seconds(30)

    let journeyId: String
    @Published private(set) var lines: [LegLine] = []
    @Published private(set) var vehicles: [Vehicle] = []
    /// Where the camera should go once the lines are known.
    var onRegion: ((MKCoordinateRegion) -> Void)?

    private var journey: Journey
    private let shapes: RouteShapeService
    private let source: FocusSource
    private let clock: AppClock
    private var refreshTask: Task<Void, Never>?
    private var isStarted = false
    private var isStopped = false
    private var isForeground = true
    /// Route focus covers the journey.
    private var isPaused = false

    private static let logger = Logger(subsystem: "com.turas", category: "JourneyModel")

    init(journey: Journey, shapes: RouteShapeService, source: FocusSource, clock: AppClock = .system) {
        self.journeyId = journey.id
        self.journey = journey
        self.shapes = shapes
        self.source = source
        self.clock = clock
    }

    /// Every stop where a leg is boarded or left, once.
    var stops: [SavedPlace] {
        var seen = Set<String>()
        return journey.ways.flatMap(\.legs).flatMap { [$0.from, $0.to] }.filter { seen.insert($0.id).inserted }
    }

    /// The vehicles running the trips in `trips` (leg 1 of the connections shown).
    func vehicles(onTrips trips: Set<String>) -> [Vehicle] {
        vehicles.filter { trips.contains($0.tripId) }
    }

    func start() async {
        guard !isStarted, !isStopped else { return }
        isStarted = true
        await loadLines()
        guard !isStopped else { return }
        startRefreshing()
    }

    /// The journey was edited: a way that went leaves the map.
    func update(_ journey: Journey) async {
        let isSameMap = Self.drawsSame(journey, self.journey)
        self.journey = journey
        if !isSameMap { await loadLines() }
    }

    private static func drawsSame(_ a: Journey, _ b: Journey) -> Bool {
        a.ways.map(\.legs) == b.ways.map(\.legs)
    }

    private func loadLines() async {
        let journey = journey
        var seen = Set<String>()
        var lines: [LegLine] = []
        for leg in journey.ways.flatMap(\.legs) where seen.insert(leg.key).inserted {
            let line = await shapes.shapes(for: leg.route.name)
                .line(direction: leg.direction, to: leg.destinations.first, passing: leg.from.coordinate)?.clCoordinates ?? []
            lines.append(LegLine(id: leg.key, mode: leg.mode, route: leg.route.name,
                                 coordinates: Self.clip(line, from: leg.from.coordinate, to: leg.to.coordinate)))
        }
        guard !isStopped, Self.drawsSame(journey, self.journey) else { return } // edited meanwhile: that load draws it
        self.lines = lines
        onRegion?(Self.region(lines: lines, stops: stops))
    }

    func stop() {
        isStopped = true
        isStarted = false
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Route focus covers the journey: the vehicles wait.
    func pause() {
        isPaused = true
        refreshTask?.cancel()
        refreshTask = nil
    }

    func resume() {
        isPaused = false
        startRefreshing()
    }

    func scenePhaseChanged(to phase: ScenePhase) {
        switch phase {
        case .active:
            guard !isForeground else { return }
            isForeground = true
            startRefreshing()
        case .background:
            isForeground = false
            refreshTask?.cancel()
            refreshTask = nil
        default:
            break
        }
    }

    private func startRefreshing() {
        refreshTask?.cancel()
        guard isStarted, isForeground, !isPaused else { return }
        let clock = clock
        let interval = Self.refreshInterval
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    guard let self else { return }
                    await self.fetchVehicles()
                }
                guard (try? await clock.sleep(interval)) != nil else { return }
            }
        }
    }

    /// Leg 1's vehicles of every way, one request per mode; a failure keeps
    /// the last ones.
    func fetchVehicles() async {
        let modes = Set(journey.ways.compactMap(\.legs.first?.mode))
        var found: [Vehicle] = []
        for mode in modes.sorted(by: { $0.rawValue < $1.rawValue }) {
            do {
                found += try await source.fetchVehicles(mode: mode)
            } catch {
                Self.logger.warning("Journey vehicles failed: \(error.localizedDescription)")
                return
            }
        }
        guard !isStopped else { return }
        vehicles = found
    }

    // MARK: - Geometry

    /// The part of `line` from the vertex nearest `from` to the one nearest
    /// `to`; the straight line between them when the line does not pass
    /// both in that order.
    nonisolated static func clip(_ line: [CLLocationCoordinate2D], from: CLLocationCoordinate2D,
                                 to: CLLocationCoordinate2D) -> [CLLocationCoordinate2D] {
        func nearest(_ point: CLLocationCoordinate2D) -> Int? {
            line.indices.min { a, b in metres(line[a], point) < metres(line[b], point) }
        }
        guard let start = nearest(from), let end = nearest(to), start < end,
              metres(line[start], from) < 300, metres(line[end], to) < 300 else { return [from, to] }
        return Array(line[start...end])
    }

    /// Every line and stop, padded, and raised clear of the search field.
    nonisolated static func region(lines: [LegLine], stops: [SavedPlace]) -> MKCoordinateRegion {
        let points = lines.flatMap(\.coordinates) + stops.map(\.coordinate)
        let latitudes = points.map(\.latitude), longitudes = points.map(\.longitude)
        guard let minLat = latitudes.min(), let maxLat = latitudes.max(),
              let minLon = longitudes.min(), let maxLon = longitudes.max() else {
            return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 53.3472, longitude: -6.2592),
                                      span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012))
        }
        let share = RouteFocusModel.searchFieldShare
        let latitudeSpan = max(0.006, (maxLat - minLat) * 1.2 / (1 - share))
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2 + latitudeSpan * share / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: latitudeSpan, longitudeDelta: max(0.006, (maxLon - minLon) * 1.25))
        )
    }

    private nonisolated static func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        GeoUtils.straightLineDistance(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude)
    }
}
