import CoreLocation
import Foundation
import os

/// Fetches data from the Turas backend server. The server polls TFI,
/// Irish Rail and Luas, and computes arrivals from the full GTFS schedule,
/// which the app cannot bundle.
actor TurasServerService {
    private let baseURL: String
    private let apiKey: String
    private let session: URLSession
    private let clockOffset: ServerClockOffset?

    private static let logger = Logger(subsystem: "com.turas", category: "TurasServerService")

    /// - Parameter session: injected by tests (a URLProtocol stub); the
    ///   default is an ephemeral session with a 10 second timeout.
    /// - Parameter clockOffset: fed from each successful response's `Date`
    ///   header; nil records nothing.
    init(config: ServerConfig, session: URLSession? = nil, clockOffset: ServerClockOffset? = nil) {
        self.baseURL = config.baseURL
        self.apiKey = config.apiKey
        self.clockOffset = clockOffset
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 10
            self.session = URLSession(configuration: configuration)
        }
    }

    // MARK: - Vehicles

    /// Fetches live vehicle positions for a transport mode.
    func fetchVehicles(mode: TransportMode) async throws -> [Vehicle] {
        let data = try await get("/api/v1/vehicles", query: [
            URLQueryItem(name: "mode", value: mode.rawValue),
        ])
        let response = try ServerJSON.decoder.decode([ServerVehicle]?.self, from: data)
        return (response ?? []).map(\.vehicle)
    }

    // MARK: - Routes and stops

    /// Fetches the routes for a mode: one entry per (agency, short name).
    func fetchRoutes(mode: TransportMode) async throws -> [TransitRoute] {
        let data = try await get("/api/v1/routes", query: [
            URLQueryItem(name: "mode", value: mode.rawValue),
        ])
        return try ServerJSON.decoder.decode([TransitRoute]?.self, from: data) ?? []
    }

    /// Fetches the ordered stops of a route in one direction. Without an
    /// agency the server uses the agency running the most trips under that
    /// short name.
    func fetchStops(route: String, agency: String?, direction: Int) async throws -> [RouteStop] {
        var query = [
            URLQueryItem(name: "route", value: route),
            URLQueryItem(name: "direction", value: String(direction)),
        ]
        if let agency, !agency.isEmpty {
            query.append(URLQueryItem(name: "agency", value: agency))
        }
        let data = try await get("/api/v1/stops", query: query)
        return try ServerJSON.decoder.decode([RouteStop]?.self, from: data) ?? []
    }

    // MARK: - Arrivals

    /// Fetches predicted arrivals for bus/train stops.
    func fetchArrivals(stopId: String, route: RouteRef, direction: Int) async throws -> [StopArrival] {
        var query = [
            URLQueryItem(name: "stop_id", value: stopId),
            URLQueryItem(name: "route", value: route.name),
            URLQueryItem(name: "direction", value: String(direction)),
        ]
        if let agency = route.agencyId {
            query.append(URLQueryItem(name: "agency", value: agency))
        }
        let data = try await get("/api/v1/arrivals", query: query)
        let response = try ServerJSON.decoder.decode([ServerStopArrival]?.self, from: data)
        return (response ?? []).map(\.stopArrival)
    }

    /// Fetches Luas arrivals (proxied by the server with a 30s cache).
    func fetchLuasArrivals(stopId: String, direction: Int, routeName: String) async throws -> [StopArrival] {
        let data = try await get("/api/v1/luas/arrivals", query: [
            URLQueryItem(name: "stop_id", value: stopId),
            URLQueryItem(name: "direction", value: String(direction)),
            URLQueryItem(name: "route", value: routeName),
        ])
        let response = try ServerJSON.decoder.decode([ServerStopArrival]?.self, from: data)
        return (response ?? []).map(\.stopArrival)
    }

    // MARK: - Home screen

    /// Fetches what is leaving near a point for one mode: the rows of the
    /// timeline and the stops they use.
    func fetchNearby(lat: Double, lon: Double, mode: TransportMode) async throws -> NearbyResponse {
        let data = try await get("/api/v1/nearby", query: [
            URLQueryItem(name: "lat", value: String(format: "%.6f", lat)),
            URLQueryItem(name: "lon", value: String(format: "%.6f", lon)),
            URLQueryItem(name: "mode", value: mode.rawValue),
        ])
        return try ServerJSON.decoder.decode(NearbyResponse.self, from: data)
    }

    /// Searches stops and routes by name. With a mode, that mode's results
    /// come first. With a point, the server also lists the routes that go to
    /// the place from stops near it, and merges same-named stops.
    func search(query: String, mode: TransportMode?, near: CLLocationCoordinate2D?) async throws -> SearchResponse {
        var items = [URLQueryItem(name: "q", value: query)]
        if let mode {
            items.append(URLQueryItem(name: "mode", value: mode.rawValue))
        }
        if let near {
            items.append(URLQueryItem(name: "lat", value: String(format: "%.6f", near.latitude)))
            items.append(URLQueryItem(name: "lon", value: String(format: "%.6f", near.longitude)))
        }
        let data = try await get("/api/v1/search", query: items)
        return try ServerJSON.decoder.decode(SearchResponse.self, from: data)
    }

    /// Fetches everything leaving one stop, or several same-named stops as
    /// one board (nearest first; the server describes the first it knows):
    /// the rows of the stop view. 404 means none is in the timetable.
    func fetchDepartures(stopIds: [String]) async throws -> StopDepartures {
        let data = try await get("/api/v1/departures", query: [
            URLQueryItem(name: "stop_id", value: stopIds.joined(separator: ",")),
        ])
        return try ServerJSON.decoder.decode(StopDepartures.self, from: data)
    }

    /// Fetches every station of a mode for the map pins. The server
    /// answers 400 for bus (~10,000 stops; the app uses /nearby instead).
    func fetchStations(mode: TransportMode) async throws -> [Station] {
        let data = try await get("/api/v1/stations", query: [
            URLQueryItem(name: "mode", value: mode.rawValue),
        ])
        return try ServerJSON.decoder.decode([Station]?.self, from: data) ?? []
    }

    // MARK: - Journeys

    /// Fetches one leg of a saved journey: the trips of a route and
    /// direction from `from` to the later stop `to` in the next 150
    /// minutes, timed at both. Without an agency the server picks one
    /// serving `from`. A server from before journeys has no such endpoint:
    /// `needsServerUpdate`, told from an unknown stop (also a 404) by the
    /// router's own body in place of the server's `{"error": ...}`.
    func fetchRides(route: RouteRef, direction: Int, from: String, to: String) async throws -> RidesResponse {
        var query = [
            URLQueryItem(name: "route", value: route.name),
            URLQueryItem(name: "direction", value: String(direction)),
            URLQueryItem(name: "from", value: from),
            URLQueryItem(name: "to", value: to),
        ]
        if let agency = route.agencyId, !agency.isEmpty {
            query.append(URLQueryItem(name: "agency", value: agency))
        }
        let data = try await get("/api/v1/rides", query: query, isNewEndpoint: true)
        return try ServerJSON.decoder.decode(RidesResponse.self, from: data)
    }

    // MARK: - Private

    private func get(_ path: String, query: [URLQueryItem], isNewEndpoint: Bool = false) async throws -> Data {
        guard let url = Self.makeURL(baseURL: baseURL, path: path, query: query) else {
            throw TurasServerError.invalidURL
        }

        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TurasServerError.invalidResponse
        }

        guard httpResponse.statusCode == 200 else {
            Self.logger.error("Server returned HTTP \(httpResponse.statusCode) for \(path)")
            if isNewEndpoint, httpResponse.statusCode == 404, (try? JSONDecoder().decode(ErrorBody.self, from: data)) == nil {
                throw TurasServerError.needsServerUpdate
            }
            throw TurasServerError.httpError(statusCode: httpResponse.statusCode)
        }

        if let clockOffset, let header = httpResponse.value(forHTTPHeaderField: "Date"),
           let serverDate = Self.parseHTTPDate(header) {
            clockOffset.record(serverDate: serverDate, deviceDate: Date())
        }

        return data
    }

    /// The server's own errors: `{"error": "unknown stop"}`.
    private struct ErrorBody: Decodable {
        let error: String
    }

    /// Parses an HTTP `Date` header ("Sat, 10 Oct 2026 11:00:00 GMT").
    static func parseHTTPDate(_ string: String) -> Date? {
        httpDateFormatter.date(from: string)
    }

    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    /// Builds a request URL, percent-encoding every query value, including
    /// characters URLComponents would otherwise leave alone ("+", "&", "=").
    static func makeURL(baseURL: String, path: String, query: [URLQueryItem]) -> URL? {
        guard var components = URLComponents(string: baseURL + path) else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        components.percentEncodedQueryItems = query.map { item in
            URLQueryItem(
                name: item.name,
                value: item.value?.addingPercentEncoding(withAllowedCharacters: allowed)
            )
        }
        return components.url
    }
}

// MARK: - Static data source

/// Where StaticDataStore gets routes and stops. TurasServerService in the
/// app; a fake in tests.
protocol StaticDataSource: Sendable {
    func fetchRoutes(mode: TransportMode) async throws -> [TransitRoute]
    func fetchStops(route: String, agency: String?, direction: Int) async throws -> [RouteStop]
}

extension TurasServerService: StaticDataSource {}

// MARK: - Home screen sources

/// Where NearbyModel gets its rows. TurasServerService in the app; a fake in tests.
protocol NearbySource: Sendable {
    func fetchNearby(lat: Double, lon: Double, mode: TransportMode) async throws -> NearbyResponse
}

/// Where SearchModel gets stop and route matches.
protocol SearchSource: Sendable {
    func search(query: String, mode: TransportMode?, near: CLLocationCoordinate2D?) async throws -> SearchResponse
}

/// Where RouteFocusModel gets vehicles and arrivals.
protocol FocusSource: Sendable {
    func fetchVehicles(mode: TransportMode) async throws -> [Vehicle]
    func fetchArrivals(stopId: String, route: RouteRef, direction: Int) async throws -> [StopArrival]
    func fetchLuasArrivals(stopId: String, direction: Int, routeName: String) async throws -> [StopArrival]
}

/// Where StopModel gets a stop's departures.
protocol StopSource: Sendable {
    func fetchDepartures(stopIds: [String]) async throws -> StopDepartures
}

/// Where StationStore gets the Luas and train station lists.
protocol StationSource: Sendable {
    func fetchStations(mode: TransportMode) async throws -> [Station]
}

/// Where the journey cards get each leg's rides.
protocol RideSource: Sendable {
    func fetchRides(route: RouteRef, direction: Int, from: String, to: String) async throws -> RidesResponse
}

extension TurasServerService: NearbySource, SearchSource, FocusSource, StopSource, StationSource, RideSource {}

// MARK: - Server JSON Models

/// Matches the server's Vehicle JSON (see the server's internal/model).
struct ServerVehicle: Decodable, Equatable {
    let id: String
    let tripId: String
    let route: String
    let agencyId: String?
    let headsign: String?
    let direction: Int
    let lat: Double
    let lon: Double
    let bearing: Float?
    let timestamp: Date
    let mode: String

    enum CodingKeys: String, CodingKey {
        case id
        case tripId = "trip_id"
        case agencyId = "agency_id"
        case route, headsign, direction, lat, lon, bearing, timestamp, mode
    }

    var vehicle: Vehicle {
        Vehicle(
            id: id,
            tripId: tripId,
            routeId: route,
            agencyId: agencyId,
            headsign: headsign,
            direction: direction,
            latitude: lat,
            longitude: lon,
            bearing: bearing,
            timestamp: timestamp,
            mode: TransportMode(rawValue: mode) ?? .bus
        )
    }
}

/// Matches the server's StopArrival JSON.
struct ServerStopArrival: Decodable, Equatable {
    let tripId: String
    let route: String
    let headsign: String?
    let delay: Int
    let predictedArrival: Date
    let isLive: Bool
    let isCancelled: Bool
    /// "live", "realtime" or "timetable"; optional on the wire.
    let source: String?

    enum CodingKeys: String, CodingKey {
        case tripId = "trip_id"
        case route, headsign, delay, source
        case predictedArrival = "predicted_arrival"
        case isLive = "is_live"
        case isCancelled = "is_cancelled"
    }

    var stopArrival: StopArrival {
        StopArrival(
            id: tripId,
            routeId: route,
            headsign: headsign,
            delay: delay,
            predictedArrival: predictedArrival,
            isLive: isLive,
            isCancelled: isCancelled,
            reportedSource: source.flatMap(DepartureSource.init(rawValue:))
        )
    }
}

/// Matches the server's error body, {"error": "..."}.
struct ServerError: Decodable, Equatable {
    let error: String
}

/// JSON decoding shared by the server models.
enum ServerJSON {
    /// Decodes RFC 3339 dates with or without fractional seconds.
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dateDecoder in
            let container = try dateDecoder.singleValueContainer()
            let string = try container.decode(String.self)
            guard let date = ServerJSON.parseDate(string) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Expected an RFC 3339 date, got \(string)"
                )
            }
            return date
        }
        return decoder
    }()

    static func parseDate(_ string: String) -> Date? {
        wholeSeconds.date(from: string) ?? fractionalSeconds.date(from: string)
    }

    private static let wholeSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let fractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

// MARK: - Errors

enum TurasServerError: LocalizedError, Equatable {
    case invalidURL
    case invalidResponse
    case httpError(statusCode: Int)
    /// The server has no such endpoint: one from before the feature.
    case needsServerUpdate

    var errorDescription: String? {
        switch self {
        case .invalidURL: "Invalid server URL"
        case .invalidResponse: "Invalid server response"
        case .httpError(let code): "Server error (HTTP \(code))"
        case .needsServerUpdate: "The server is too old for this"
        }
    }
}
