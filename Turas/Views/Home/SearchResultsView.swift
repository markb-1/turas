import CoreLocation
import SwiftUI

/// Search results in up to four groups: Routes to <place>, Routes, Stops,
/// Places, in the order `SearchModel` gives (a route's own name puts Routes
/// first). Scrolling hides the keyboard.
struct SearchResultsView: View {
    @ObservedObject var search: SearchModel
    /// Map centre, for telling same-name stops apart by distance.
    let mapCentre: CLLocationCoordinate2D
    let onSelectRouteThere: (RouteThereResult) -> Void
    let onSelectStop: (StopSearchResult) -> Void
    let onSelectRoute: (RouteSearchResult) -> Void
    let onSelectPlace: (PlaceResult) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    // MARK: - Text

    /// "Routes to Dundrum": the query as typed, with each word capitalised
    /// when it was typed all in lower case.
    nonisolated static func routesThereTitle(query: String) -> String {
        let place = query == query.lowercased() ? query.capitalized : query
        return "Routes to \(place)"
    }

    /// "towards Dundrum Luas Station".
    nonisolated static func routeThereTitle(_ route: RouteThereResult) -> String {
        "towards \(route.destination)"
    }

    /// "from Dame Street · 4 min walk" (the walk from the map centre, at the
    /// app's walking speed); the distance when it is too far to walk.
    nonisolated static func routeThereSubtitle(_ route: RouteThereResult) -> String {
        "from \(route.from.name) · \(walk(route.from.distanceMetres))"
    }

    /// "Route 14 to Dundrum Luas, from Dame Street, 4 minutes' walk", with
    /// the operator after the route when another shares its name.
    nonisolated static func routeThereLabel(_ route: RouteThereResult, showsOperator: Bool) -> String {
        let name = AccessibilityText.route(name: route.name, operatorName: showsOperator ? route.operatorLabel : nil)
        let toward = showsOperator ? ", to \(route.destination)" : " to \(route.destination)"
        let minutes = walkingMinutes(route.from.distanceMetres)
        let walk = minutes.map { $0 == 1 ? "1 minute's walk" : "\($0) minutes' walk" }
            ?? AccessibilityText.distance(metres: route.from.distanceMetres)
        return "\(name)\(toward), from \(route.from.name), \(walk)"
    }

    /// The route names two operators share among the results: those rows
    /// name their operator.
    nonisolated static func sharedRouteNames(routesThere: [RouteThereResult], routes: [RouteSearchResult]) -> Set<String> {
        var agencies: [String: Set<String>] = [:]
        for route in routesThere { agencies[route.name, default: []].insert(route.agencyId) }
        for route in routes { agencies[route.name, default: []].insert(route.agencyId) }
        return Set(agencies.filter { $0.value.count > 1 }.keys)
    }

    private nonisolated static func walkingMinutes(_ metres: Int) -> Int? {
        let minutes = GeoUtils.walkingMinutes(metres: Double(metres))
        return minutes <= RouteFocusModel.maxWalkingMinutes ? minutes : nil
    }

    private nonisolated static func walk(_ metres: Int) -> String {
        walkingMinutes(metres).map(DepartureFormatting.walkText(minutes:)) ?? DepartureFormatting.distanceText(metres: metres)
    }

    /// "Bus · 4 stops · 1.2 km": modes, how many bus stops the row stands
    /// for when more than one, then distance from the map centre, so same-name
    /// stops can be told apart.
    nonisolated static func stopSubtitle(_ stop: StopSearchResult, from centre: CLLocationCoordinate2D) -> String {
        let parts = stop.modes.map(\.label) + count(stop) + [DepartureFormatting.distanceText(metres: metres(to: stop, from: centre))]
        return parts.joined(separator: " · ")
    }

    /// "Stop, College Green, Bus, 1.2 kilometres" for VoiceOver.
    nonisolated static func stopLabel(_ stop: StopSearchResult, from centre: CLLocationCoordinate2D) -> String {
        let parts = [AccessibilityText.stop(name: stop.name)] + stop.modes.map(\.label) + count(stop)
            + [AccessibilityText.distance(metres: metres(to: stop, from: centre))]
        return parts.joined(separator: ", ")
    }

    /// "4 stops" for a row of several bus stops. A Luas or rail station's
    /// platforms are one place to a rider.
    private nonisolated static func count(_ stop: StopSearchResult) -> [String] {
        let isBus = !stop.modes.isEmpty && stop.modes.allSatisfy { $0 == .bus }
        return isBus && stop.stopIds.count > 1 ? ["\(stop.stopIds.count) stops"] : []
    }

    /// "Route 39A, Dublin Bus, Ongar and UCD" for VoiceOver.
    nonisolated static func routeLabel(_ route: RouteSearchResult) -> String {
        let label = AccessibilityText.route(name: route.name, operatorName: route.operatorLabel)
        let headsigns = [route.headsign(for: 0), route.headsign(for: 1)].compactMap { $0 }
        return headsigns.isEmpty ? label : "\(label), \(headsigns.joined(separator: " and "))"
    }

    /// "Place, Tesco, Baggot Street, Dublin" for VoiceOver.
    nonisolated static func placeLabel(_ place: PlaceResult) -> String {
        (["Place", place.name] + [place.subtitle].compactMap { $0 }).joined(separator: ", ")
    }

    private nonisolated static func metres(to stop: StopSearchResult, from centre: CLLocationCoordinate2D) -> Int {
        Int(GeoUtils.straightLineDistance(lat1: centre.latitude, lon1: centre.longitude, lat2: stop.lat, lon2: stop.lon).rounded())
    }

    private var query: String { search.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: - Body

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.cardSpacing) {
                if query.isEmpty {
                    Text("Type a stop, a route number or a place.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                        .padding(.top, 8)
                } else if search.results.isEmpty, !search.isSearching, !search.serverFailed {
                    Text("No matches for “\(query)”.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                        .padding(.top, 8)
                        .accessibilityIdentifier("search.empty")
                } else {
                    if search.serverFailed, !search.isSearching {
                        StatusBanner(kind: .warning, message: "Couldn't search stops and routes.", actionTitle: "Retry", action: search.retry)
                            .padding(.top, 8)
                    }
                    let shared = Self.sharedRouteNames(routesThere: search.results.routesThere, routes: search.results.routes)
                    ForEach(search.results.order, id: \.self) { section in
                        self.section(section, shared: shared)
                    }
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, Theme.gutter)
        }
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("search.results")
    }

    @ViewBuilder
    private func section(_ section: SearchModel.Section, shared: Set<String>) -> some View {
        switch section {
        case .routesThere:
            group(Self.routesThereTitle(query: query), id: "routesThere", items: search.results.routesThere) { route in
                routeThereRow(route, showsOperator: shared.contains(route.name))
            }
        case .routes:
            group("Routes", id: "routes", items: search.results.routes) { route in
                routeRow(route)
            }
        case .stops:
            group("Stops", id: "stops", items: search.results.stops) { stop in
                row(id: "search.stop.\(stop.id)", title: stop.name,
                    subtitle: Self.stopSubtitle(stop, from: mapCentre),
                    label: Self.stopLabel(stop, from: mapCentre),
                    hint: stop.stopIds.count > 1 ? "Shows departures from these stops" : "Shows departures from this stop") { onSelectStop(stop) }
            }
        case .places:
            group("Places", id: "places", items: Array(search.results.places.enumerated()), key: \.offset) { indexed in
                row(id: "search.place.\(indexed.offset)", title: indexed.element.name,
                    subtitle: indexed.element.subtitle ?? "", label: Self.placeLabel(indexed.element),
                    hint: "Moves the map there") { onSelectPlace(indexed.element) }
            }
        }
    }

    private func routeThereRow(_ route: RouteThereResult, showsOperator: Bool) -> some View {
        Button {
            onSelectRouteThere(route)
        } label: {
            routeCard(name: route.name, mode: route.mode) {
                Text(Self.routeThereTitle(route))
                    .font(.body)
                    .foregroundStyle(Theme.ink)
                Text(Self.routeThereSubtitle(route))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                if showsOperator {
                    Text(route.operatorLabel)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.routeThereLabel(route, showsOperator: showsOperator))
        .accessibilityHint("Shows this route's times at that stop")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("search.routeThere.\(route.id)")
    }

    private func routeRow(_ route: RouteSearchResult) -> some View {
        Button {
            onSelectRoute(route)
        } label: {
            routeCard(name: route.name, mode: route.mode) {
                let headsigns = [route.headsign(for: 0), route.headsign(for: 1)].compactMap { $0 }.joined(separator: " ⇄ ")
                if !headsigns.isEmpty {
                    Text(headsigns)
                        .font(.body)
                        .foregroundStyle(Theme.ink)
                }
                Text(route.operatorLabel)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.routeLabel(route))
        .accessibilityHint("Shows this route on the map")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("search.route.\(route.id)")
    }

    /// The badge beside the text; at accessibility type sizes the text goes
    /// under the badge, where it has the whole width.
    private func routeCard<Lines: View>(name: String, mode: TransportMode, @ViewBuilder lines: () -> Lines) -> some View {
        let text = VStack(alignment: .leading, spacing: 2) { lines() }
            .fixedSize(horizontal: false, vertical: true)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    RouteBadge(route: name, mode: mode)
                    text
                }
            } else {
                HStack(spacing: 10) {
                    RouteBadge(route: name, mode: mode)
                    text
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.cardPadding)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    @ViewBuilder
    private func group<Item: Identifiable, Row: View>(_ title: String, id: String, items: [Item], @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        group(title, id: id, items: items, key: \.id, row: row)
    }

    @ViewBuilder
    private func group<Item, Key: Hashable, Row: View>(_ title: String, id: String, items: [Item], key: KeyPath<Item, Key>,
                                                      @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.muted)
                // Above the keyboard there is room for a few lines: at the
                // largest sizes the results, not their headings, get it.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("search.header.\(id)")
            ForEach(items, id: key) { item in
                row(item)
            }
        }
    }

    private func row(id: String, title: String, subtitle: String, label: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(Theme.ink)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.cardPadding)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(id)
    }
}
