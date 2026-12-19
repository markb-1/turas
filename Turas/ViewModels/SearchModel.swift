import CoreLocation
import Foundation
import os

/// One search box, four groups: routes that go to the place, routes and
/// stops from the server, places from MapKit. Typing is debounced 250 ms; the
/// server and MapKit are queried together and either may fail without hiding
/// the other. A newer query cancels the older one, and an older answer is
/// never applied.
@MainActor
final class SearchModel: ObservableObject {
    enum Section: Equatable, Sendable {
        case routesThere, routes, stops, places
    }

    struct Results: Equatable, Sendable {
        var routesThere: [RouteThereResult] = []
        var stops: [StopSearchResult] = []
        var routes: [RouteSearchResult] = []
        var places: [PlaceResult] = []
        /// The order the groups show in (empty ones are skipped).
        var order: [Section] = SearchModel.placeOrder

        var isEmpty: Bool { routesThere.isEmpty && stops.isEmpty && routes.isEmpty && places.isEmpty }

        static let none = Results()
    }

    /// A place: how to get there first.
    nonisolated static let placeOrder: [Section] = [.routesThere, .routes, .stops, .places]
    /// A route's own name: that route first.
    nonisolated static let routeOrder: [Section] = [.routes, .routesThere, .stops, .places]

    static let debounce: Duration = .milliseconds(250)
    nonisolated static let groupLimit = 8
    /// The longest query the server accepts.
    static let maxQueryLength = 64

    /// The text in the search field. Setting it schedules a search.
    @Published var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    @Published private(set) var results = Results.none
    /// True from the first keystroke until results (or nothing) arrive.
    @Published private(set) var isSearching = false
    /// The last search got no answer from the server, so missing stops and
    /// routes mean nothing.
    @Published private(set) var serverFailed = false
    @Published private(set) var mode: TransportMode
    /// Where to search from: the timeline's place (HomeModel keeps it). The
    /// server lists the routes that go to the place from stops near it, and
    /// merges same-named stops only when given it.
    var near: CLLocationCoordinate2D?

    private let source: SearchSource
    private let places: PlaceSearching
    private let clock: AppClock
    private var task: Task<Void, Never>?
    private var generation = 0

    private nonisolated static let logger = Logger(subsystem: "com.turas", category: "SearchModel")

    init(source: SearchSource, places: PlaceSearching, clock: AppClock = .system, mode: TransportMode = .bus) {
        self.source = source
        self.places = places
        self.clock = clock
        self.mode = mode
    }

    /// The mode whose results come first. Re-runs the current query.
    func setMode(_ mode: TransportMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        queryChanged()
    }

    /// Searches for the same text again (the Retry button).
    func retry() {
        queryChanged()
    }

    /// Back to the timeline: no text, no results, nothing pending.
    func clear() {
        query = ""
        if results != .none || isSearching {
            // The didSet only fires on a change; an already-empty query
            // still needs the pending work dropped.
            queryChanged()
        }
    }

    // MARK: - Searching

    private func queryChanged() {
        task?.cancel()
        task = nil
        generation += 1
        let generation = generation
        let text = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxQueryLength))
        guard !text.isEmpty else {
            results = .none
            serverFailed = false
            isSearching = false
            return
        }
        isSearching = true
        let (source, places, clock, mode, near) = (source, places, clock, mode, near)
        task = Task { [weak self] in
            guard (try? await clock.sleep(Self.debounce)) != nil else { return }
            async let server: SearchResponse? = {
                do {
                    return try await source.search(query: text, mode: mode, near: near)
                } catch {
                    if !ServerErrorText.isCancellation(error) {
                        Self.logger.warning("Search failed: \(error.localizedDescription)")
                    }
                    return nil
                }
            }()
            async let found: [PlaceResult] = {
                do {
                    return try await places.searchPlaces(text)
                } catch {
                    if !ServerErrorText.isCancellation(error) {
                        Self.logger.warning("Place search failed: \(error.localizedDescription)")
                    }
                    return []
                }
            }()
            let (response, placeResults) = await (server, found)
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            self.results = Self.results(query: text, response: response, places: placeResults)
            self.serverFailed = response == nil
            self.isSearching = false
        }
    }

    /// The groups to show for an answer. When routes go there, the routes
    /// that matched only by a headsign go: they are the two-ended rows
    /// ("Glencullen ⇄ Dundrum Luas") the routes there say better. A query
    /// that is a route's name puts the routes first.
    nonisolated static func results(query: String, response: SearchResponse?, places: [PlaceResult]) -> Results {
        let folded = SearchText.fold(query)
        let routesThere = Array((response?.routesThere ?? []).prefix(groupLimit))
        var routes = response?.routes ?? []
        if !routesThere.isEmpty {
            routes = routes.filter { SearchText.fold($0.name).hasPrefix(folded) }
        }
        let isRouteName = !folded.isEmpty && routes.contains { SearchText.fold($0.name) == folded }
        return Results(
            routesThere: routesThere,
            stops: Array((response?.stops ?? []).prefix(groupLimit)),
            routes: Array(routes.prefix(groupLimit)),
            places: Array(places.filter(isInIreland).prefix(groupLimit)),
            order: isRouteName ? routeOrder : placeOrder
        )
    }

    /// MapKit can answer with places far outside the region it was given;
    /// those would fly the map off the transit network.
    nonisolated static func isInIreland(_ place: PlaceResult) -> Bool {
        (51.3...55.5).contains(place.lat) && (-10.8...(-5.3)).contains(place.lon)
    }
}
