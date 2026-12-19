import CoreLocation
import Foundation

/// Stops and routes matching a query (GET /api/v1/search). Places come from
/// MapKit on the device, not from the server.
struct SearchResponse: Decodable, Equatable, Sendable {
    let stops: [StopSearchResult]
    let routes: [RouteSearchResult]
    /// The routes that go to a stop matching the query, each from a stop
    /// near the searched point. Nil from a server without the field (or a
    /// search sent without a point).
    let routesThere: [RouteThereResult]?

    static let empty = SearchResponse(stops: [], routes: [])

    init(stops: [StopSearchResult], routes: [RouteSearchResult], routesThere: [RouteThereResult]? = nil) {
        self.stops = stops
        self.routes = routes
        self.routesThere = routesThere
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stops = try container.decodeIfPresent([StopSearchResult].self, forKey: .stops) ?? []
        routes = try container.decodeIfPresent([RouteSearchResult].self, forKey: .routes) ?? []
        routesThere = try container.decodeIfPresent([RouteThereResult].self, forKey: .routesThere)
    }

    private enum CodingKeys: String, CodingKey {
        case stops, routes
        case routesThere = "routes_there"
    }
}

/// A stop found by name. Selecting it opens the stop view. Same-named stops
/// of one mode close together come as one result (`stopIds`, nearest the
/// searched point first) from a server given that point.
struct StopSearchResult: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let lat: Double
    let lon: Double
    /// Modes serving the stop; unknown mode names are dropped.
    let modes: [TransportMode]
    /// Every stop this result stands for, `id` first; just `id` from a
    /// server that does not merge.
    let stopIds: [String]

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    init(id: String, name: String, lat: Double, lon: Double, modes: [TransportMode], stopIds: [String] = []) {
        self.id = id
        self.name = name
        self.lat = lat
        self.lon = lon
        self.modes = modes
        self.stopIds = Self.members(id: id, stopIds: stopIds)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        lat = try container.decode(Double.self, forKey: .lat)
        lon = try container.decode(Double.self, forKey: .lon)
        let rawModes = try container.decodeIfPresent([String].self, forKey: .modes) ?? []
        modes = rawModes.compactMap(TransportMode.init(rawValue:))
        let rawIds = try container.decodeIfPresent([String].self, forKey: .stopIds) ?? []
        stopIds = Self.members(id: id, stopIds: rawIds)
    }

    /// `id` first (it is the one the result is placed at), then the others
    /// in the server's order, once each.
    private static func members(id: String, stopIds: [String]) -> [String] {
        var seen: Set<String> = [id]
        return [id] + stopIds.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, lat, lon, modes
        case stopIds = "stop_ids"
    }
}

/// A route that goes to the searched place: the direction heading there and
/// the stop near the searched point to catch it from. Selecting it opens
/// route focus at `from`, listing only the trips to one of `headsigns`.
struct RouteThereResult: OperatorLabelling, Decodable, Identifiable, Hashable, Sendable {
    struct FromStop: Decodable, Hashable, Sendable {
        let id: String
        let name: String
        let lat: Double
        let lon: Double
        /// Metres from the searched point.
        let distanceMetres: Int

        private enum CodingKeys: String, CodingKey {
            case id, name, lat, lon
            case distanceMetres = "distance_m"
        }
    }

    struct ToStop: Decodable, Hashable, Sendable {
        let id: String
        let name: String
    }

    let name: String
    let agencyId: String
    let agencyName: String?
    let mode: TransportMode
    let direction: Int
    /// The busiest pattern's destination; nil when the feed has none.
    let headsign: String?
    /// Every destination of the trips that call at `from` and then `to`.
    let headsigns: [String]
    let from: FromStop
    let to: ToStop

    var id: String { "\(agencyId)|\(name)|\(direction)" }
    var ref: RouteRef { RouteRef(name: name, agencyId: agencyId) }

    /// The headsign to show: the result's own, else the first of the list,
    /// else the stop it goes to.
    var destination: String {
        if let headsign, !headsign.isEmpty { return headsign }
        return headsigns.first { !$0.isEmpty } ?? to.name
    }

    init(
        name: String,
        agencyId: String,
        agencyName: String? = nil,
        mode: TransportMode,
        direction: Int,
        headsign: String?,
        headsigns: [String] = [],
        from: FromStop,
        to: ToStop
    ) {
        self.name = name
        self.agencyId = agencyId
        self.agencyName = agencyName
        self.mode = mode
        self.direction = direction
        self.headsign = headsign
        self.headsigns = headsigns
        self.from = from
        self.to = to
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        agencyId = try container.decodeIfPresent(String.self, forKey: .agencyId) ?? ""
        agencyName = try container.decodeIfPresent(String.self, forKey: .agencyName)
        let rawMode = try container.decodeIfPresent(String.self, forKey: .mode) ?? ""
        mode = TransportMode(rawValue: rawMode) ?? .bus
        direction = try container.decodeIfPresent(Int.self, forKey: .direction) ?? 0
        let rawHeadsign = try container.decodeIfPresent(String.self, forKey: .headsign)
        headsign = rawHeadsign?.isEmpty == false ? rawHeadsign : nil
        headsigns = (try container.decodeIfPresent([String].self, forKey: .headsigns) ?? []).filter { !$0.isEmpty }
        from = try container.decode(FromStop.self, forKey: .from)
        to = try container.decode(ToStop.self, forKey: .to)
    }

    private enum CodingKeys: String, CodingKey {
        case name, mode, direction, headsign, headsigns, from, to
        case agencyId = "agency_id"
        case agencyName = "agency_name"
    }
}

/// A route found by short name or headsign. Selecting it opens route focus.
struct RouteSearchResult: RouteLabelling, Decodable, Identifiable, Hashable, Sendable {
    let name: String
    let agencyId: String
    let agencyName: String?
    let mode: TransportMode
    let headsignOutbound: String?
    let headsignInbound: String?

    var id: String { "\(agencyId)|\(name)" }
    var ref: RouteRef { RouteRef(name: name, agencyId: agencyId) }

    init(
        name: String,
        agencyId: String,
        agencyName: String? = nil,
        mode: TransportMode,
        headsignOutbound: String? = nil,
        headsignInbound: String? = nil
    ) {
        self.name = name
        self.agencyId = agencyId
        self.agencyName = agencyName
        self.mode = mode
        self.headsignOutbound = headsignOutbound
        self.headsignInbound = headsignInbound
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        agencyId = try container.decodeIfPresent(String.self, forKey: .agencyId) ?? ""
        agencyName = try container.decodeIfPresent(String.self, forKey: .agencyName)
        let rawMode = try container.decodeIfPresent(String.self, forKey: .mode) ?? ""
        mode = TransportMode(rawValue: rawMode) ?? .bus
        headsignOutbound = try container.decodeIfPresent(String.self, forKey: .headsignOutbound)
        headsignInbound = try container.decodeIfPresent(String.self, forKey: .headsignInbound)
    }

    private enum CodingKeys: String, CodingKey {
        case name, mode
        case agencyId = "agency_id"
        case agencyName = "agency_name"
        case headsignOutbound = "headsign_outbound"
        case headsignInbound = "headsign_inbound"
    }
}

/// A place found by MapKit local search. Selecting it flies the map there.
struct PlaceResult: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let subtitle: String?
    let lat: Double
    let lon: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}

/// Search text in the server's normalised form (its `fold.Normalize`): lower
/// case, no diacritics, apostrophes dropped and every other run of
/// punctuation or space one space, so the app can tell which routes the
/// server matched by name.
enum SearchText {
    static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_IE"))
        var out = ""
        var pendingSpace = false
        for character in folded {
            if character == "'" || character == "’" || character == "‘" { continue }
            if character.isLetter || character.isNumber {
                if pendingSpace, !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.append(character)
            } else {
                pendingSpace = true
            }
        }
        return out
    }
}
