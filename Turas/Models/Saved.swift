import CoreLocation
import Foundation

/// A stop as saved: where it is and what it is called when saved. A
/// journey's legs (next) use the same shape for their stops.
struct SavedPlace: Codable, Hashable, Sendable {
    let id: String
    let name: String
    let lat: Double
    let lon: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}

/// A starred stop view: the stop (or several same-named ones as one board)
/// and its mode.
struct SavedStop: Codable, Hashable, Identifiable, Sendable {
    let stop: SavedPlace
    let mode: TransportMode
    /// Every stop the board shows, `stop.id` first.
    let memberIds: [String]

    init(_ target: StopTarget, name: String? = nil) {
        stop = SavedPlace(id: target.id, name: name ?? target.name, lat: target.lat, lon: target.lon)
        mode = target.mode
        memberIds = target.memberIds
    }

    /// One entry per stop and mode.
    var id: String { "\(mode.rawValue)|\(stop.id)" }

    var target: StopTarget {
        StopTarget(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon, mode: mode, memberIds: memberIds)
    }
}

/// A starred route focus: a route, direction and stop, and the destinations
/// its times were narrowed to ("14 to Dundrum Luas" stays that run). No
/// destinations: every trip that way.
struct SavedRouteStop: Codable, Hashable, Identifiable, Sendable {
    let route: RouteRef
    let mode: TransportMode
    let direction: Int
    /// The destination the header shows; nil when none is known.
    let headsign: String?
    let stop: SavedPlace
    let destinations: [String]

    /// One entry per route, direction, stop and set of destinations.
    var id: String {
        [mode.rawValue, route.agencyId ?? "", route.name, String(direction), stop.id, destinations.joined(separator: "+")]
            .joined(separator: "|")
    }

    var target: RouteFocusTarget {
        var target = RouteFocusTarget(route: route, mode: mode, direction: direction, headsign: headsign,
                                      stop: FocusStop(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon))
        target.destinations = destinations
        target.listsAll = destinations.isEmpty
        return target
    }

    /// The arrivals going to the saved destinations (or not saying), as
    /// route focus narrows them; all of them when none matches or none was
    /// saved.
    func narrowed(_ arrivals: [StopArrival]) -> [StopArrival] {
        guard !destinations.isEmpty else { return arrivals }
        let matching = arrivals.filter { arrival in
            guard let headsign = arrival.headsign, !headsign.isEmpty else { return true }
            return destinations.contains(headsign)
        }
        return matching.isEmpty ? arrivals : matching
    }

    /// The Saved tab's row for it: the next three times, as a timeline row.
    func departure(from arrivals: [StopArrival], distanceMetres: Int?) -> NearbyDeparture {
        let times = narrowed(arrivals).prefix(3).map { arrival in
            DepartureTime(tripId: arrival.id, at: arrival.predictedArrival, delay: arrival.delay,
                          source: arrival.source, cancelled: arrival.isCancelled)
        }
        return NearbyDeparture(route: route.name, agencyId: route.agencyId ?? "", direction: direction,
                               headsign: headsign ?? destinations.first, stopId: stop.id,
                               distanceM: distanceMetres ?? 0, times: Array(times))
    }
}

/// Everything saved, stored as one JSON document under `turas.saved.v1`:
/// `{"journeys": [...], "stops": [...], "routes": [...]}`, each in the user's
/// order. A missing key reads as empty and an entry that does not decode is
/// skipped. When it writes (`FavouritesStore`), keys,
/// entries and fields this build does not know are kept, so no version
/// needs a migration and an older build loses nothing a newer one wrote.
struct SavedList: Codable, Equatable, Sendable {
    var stops: [SavedStop] = []
    var routes: [SavedRouteStop] = []
    var journeys: [Journey] = []

    var isEmpty: Bool { stops.isEmpty && routes.isEmpty && journeys.isEmpty }

    init(stops: [SavedStop] = [], routes: [SavedRouteStop] = [], journeys: [Journey] = []) {
        self.stops = stops
        self.routes = routes
        self.journeys = journeys
    }

    /// Every leg of every way, each once (ways can share one).
    var journeyLegs: [Journey.Leg] {
        var seen = Set<String>()
        return journeys.flatMap { $0.ways.flatMap(\.legs) }.filter { seen.insert($0.key).inserted }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stops = (try? container.decodeIfPresent([Lenient<SavedStop>].self, forKey: .stops))?.compactMap(\.value) ?? []
        routes = (try? container.decodeIfPresent([Lenient<SavedRouteStop>].self, forKey: .routes))?.compactMap(\.value) ?? []
        journeys = (try? container.decodeIfPresent([Lenient<Journey>].self, forKey: .journeys))?.compactMap(\.value) ?? []
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case stops, routes, journeys
    }
}

/// An array element that may not decode (a mode a later build added): nil
/// instead of failing the whole list.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// The home screen's tabs: what is saved, then the timeline per mode.
enum HomeTab: String, CaseIterable, Identifiable, Sendable {
    case saved
    case bus
    case luas
    case train

    init(_ mode: TransportMode) {
        switch mode {
        case .bus: self = .bus
        case .luas: self = .luas
        case .train: self = .train
        }
    }

    var id: String { rawValue }

    /// The timeline's mode; nil for Saved.
    var mode: TransportMode? { TransportMode(rawValue: rawValue) }

    var label: String { mode?.label ?? "Saved" }

    var iconName: String { mode?.iconName ?? "star.fill" }
}
