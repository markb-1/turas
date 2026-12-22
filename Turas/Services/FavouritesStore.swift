import Foundation

/// A route the user selected, as stored in UserDefaults.
struct SavedRoute: Codable, Hashable, Identifiable, Sendable {
    let mode: TransportMode
    let route: RouteRef
    /// The direction chosen, if any; selecting the entry restores it.
    let direction: Int?
    /// Operator name, shown when two agencies share the route name.
    let agencyName: String?

    /// One entry per route: a later selection of the same route replaces
    /// the earlier one whatever its direction.
    var id: String { "\(mode.rawValue)|\(route.agencyId ?? "")|\(route.name)" }

    /// Whether two entries are the same route. An entry saved without an
    /// agency (from the bundled list or an older server) matches the same
    /// name under any agency, so entries do not split when the route list
    /// gains agency IDs.
    func isSameRoute(as other: SavedRoute) -> Bool {
        guard mode == other.mode, route.name == other.route.name else { return false }
        guard let a = route.agencyId, let b = other.route.agencyId else { return true }
        return a == b
    }
}

/// What the user keeps on the device, in UserDefaults: recent routes, the
/// saved stops, routes and journeys (`SavedList`, under `turas.saved.v1`) and the last
/// home tab. Nothing here leaves the device.
@MainActor
final class FavouritesStore: ObservableObject {
    static let maxRecents = 20

    /// Most recent first, at most `maxRecents`.
    @Published private(set) var recents: [SavedRoute]
    /// The Saved tab's stops and routes, in the user's order.
    @Published private(set) var saved: SavedList

    private let defaults: UserDefaults
    private static let recentsKey = "turas.recentRoutes.v1"
    static let savedKey = "turas.saved.v1"
    private static let lastTabKey = "turas.lastTab.v1"
    /// The old starred routes, never shown: removed on first launch.
    private static let oldStarredKey = "turas.starredRoutes.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.recents = Self.load(Self.recentsKey, from: defaults)
        self.saved = defaults.data(forKey: Self.savedKey).flatMap { try? JSONDecoder().decode(SavedList.self, from: $0) } ?? SavedList()
        defaults.removeObject(forKey: Self.oldStarredKey)
    }

    // MARK: - Recents

    func recents(for mode: TransportMode) -> [SavedRoute] {
        recents.filter { $0.mode == mode }
    }

    /// Records a selection as the most recent, replacing any earlier entry
    /// for the same route.
    func recordSelection(_ entry: SavedRoute) {
        recents.removeAll { $0.isSameRoute(as: entry) }
        recents.insert(entry, at: 0)
        if recents.count > Self.maxRecents {
            recents.removeLast(recents.count - Self.maxRecents)
        }
        if let data = try? JSONEncoder().encode(recents) {
            defaults.set(data, forKey: Self.recentsKey)
        }
    }

    // MARK: - Last tab

    /// The tab the app reopens on; Bus at first.
    var lastTab: HomeTab {
        get { defaults.string(forKey: Self.lastTabKey).flatMap(HomeTab.init(rawValue:)) ?? .bus }
        set { defaults.set(newValue.rawValue, forKey: Self.lastTabKey) }
    }

    // MARK: - Saved stops

    func isSaved(_ stop: SavedStop) -> Bool {
        saved.stops.contains { $0.id == stop.id }
    }

    /// Adds the stop at the end (`index` puts back one taken away), unless
    /// it is already saved.
    func save(_ stop: SavedStop, at index: Int? = nil) {
        guard !isSaved(stop) else { return }
        saved.stops.insert(stop, at: min(index ?? saved.stops.count, saved.stops.count))
        write()
    }

    /// Takes the stop away; returns where it was, for Undo.
    @discardableResult
    func remove(_ stop: SavedStop) -> Int? {
        guard let index = saved.stops.firstIndex(where: { $0.id == stop.id }) else { return nil }
        saved.stops.remove(at: index)
        write()
        return index
    }

    func moveStops(from offsets: IndexSet, to destination: Int) {
        saved.stops.move(fromOffsets: offsets, toOffset: destination)
        write()
    }

    func deleteStops(at offsets: IndexSet) {
        saved.stops.remove(atOffsets: offsets)
        write()
    }

    // MARK: - Saved routes

    func isSaved(_ route: SavedRouteStop) -> Bool {
        saved.routes.contains { $0.id == route.id }
    }

    /// The saved entry for the same route, direction and stop, whatever
    /// destinations it was narrowed to: route focus's star shows it filled
    /// and takes it away.
    func savedEntry(matching route: SavedRouteStop) -> SavedRouteStop? {
        saved.routes.first {
            $0.mode == route.mode && $0.route == route.route && $0.direction == route.direction && $0.stop.id == route.stop.id
        }
    }

    func save(_ route: SavedRouteStop, at index: Int? = nil) {
        guard !isSaved(route) else { return }
        saved.routes.insert(route, at: min(index ?? saved.routes.count, saved.routes.count))
        write()
    }

    @discardableResult
    func remove(_ route: SavedRouteStop) -> Int? {
        guard let index = saved.routes.firstIndex(where: { $0.id == route.id }) else { return nil }
        saved.routes.remove(at: index)
        write()
        return index
    }

    func moveRoutes(from offsets: IndexSet, to destination: Int) {
        saved.routes.move(fromOffsets: offsets, toOffset: destination)
        write()
    }

    func deleteRoutes(at offsets: IndexSet) {
        saved.routes.remove(atOffsets: offsets)
        write()
    }

    // MARK: - Journeys

    func journey(id: String) -> Journey? {
        saved.journeys.first { $0.id == id }
    }

    /// Adds a journey at the end (`index` puts back one taken away).
    func save(_ journey: Journey, at index: Int? = nil) {
        guard self.journey(id: journey.id) == nil else { return }
        saved.journeys.insert(journey, at: min(index ?? saved.journeys.count, saved.journeys.count))
        write()
    }

    /// Adds a way to a saved journey, after its others.
    func add(_ way: Journey.Way, to journeyId: String) {
        guard let index = saved.journeys.firstIndex(where: { $0.id == journeyId }) else { return }
        saved.journeys[index].ways.append(way)
        write()
    }

    /// Replaces a saved journey with an edited copy (renamed, a walk changed,
    /// ways reordered or taken away). One with no ways left goes.
    func update(_ journey: Journey) {
        guard let index = saved.journeys.firstIndex(where: { $0.id == journey.id }) else { return }
        if journey.ways.isEmpty {
            saved.journeys.remove(at: index)
        } else {
            saved.journeys[index] = journey
        }
        write()
    }

    @discardableResult
    func remove(_ journey: Journey) -> Int? {
        guard let index = saved.journeys.firstIndex(where: { $0.id == journey.id }) else { return nil }
        saved.journeys.remove(at: index)
        write()
        return index
    }

    func moveJourneys(from offsets: IndexSet, to destination: Int) {
        saved.journeys.move(fromOffsets: offsets, toOffset: destination)
        write()
    }

    func deleteJourneys(at offsets: IndexSet) {
        saved.journeys.remove(atOffsets: offsets)
        write()
    }

    // MARK: - Storage

    /// Writes the list into the stored document without losing what this
    /// build cannot read: other keys (a later build's journeys) stay as they
    /// were, an entry that does not decode stays in its place, and an entry
    /// this build shows keeps the fields it does not know (a later build's
    /// label), with its own fields written over them.
    private func write() {
        var document = defaults.data(forKey: Self.savedKey)
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        document[SavedList.CodingKeys.stops.rawValue] = Self.merge(saved.stops, into: document[SavedList.CodingKeys.stops.rawValue])
        document[SavedList.CodingKeys.routes.rawValue] = Self.merge(saved.routes, into: document[SavedList.CodingKeys.routes.rawValue])
        document[SavedList.CodingKeys.journeys.rawValue] = Self.merge(saved.journeys, into: document[SavedList.CodingKeys.journeys.rawValue])
        if let data = try? JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]) {
            defaults.set(data, forKey: Self.savedKey)
        }
    }

    /// `items` in their order, each over its stored object (matched by ID),
    /// with the stored entries that do not decode put back at their indices.
    nonisolated static func merge<Item: Codable & Identifiable>(_ items: [Item], into stored: Any?) -> [Any] where Item.ID == String {
        var known: [String: [String: Any]] = [:]
        var unreadable: [(index: Int, entry: Any)] = []
        for (index, entry) in ((stored as? [Any]) ?? []).enumerated() {
            guard JSONSerialization.isValidJSONObject(entry),
                  let data = try? JSONSerialization.data(withJSONObject: entry),
                  let item = try? JSONDecoder().decode(Item.self, from: data) else {
                unreadable.append((index, entry))
                continue
            }
            if known[item.id] == nil, let object = entry as? [String: Any] {
                known[item.id] = object
            }
        }
        var merged: [Any] = items.compactMap { item in
            guard let data = try? JSONEncoder().encode(item),
                  let ours = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return deepMerge(ours, over: known[item.id] ?? [:])
        }
        for (index, entry) in unreadable {
            merged.insert(entry, at: min(index, merged.count))
        }
        return merged
    }

    /// `ours` over `theirs`: objects in both merge, as do the objects of two
    /// lists matched by their "id" (a journey's ways), or by place when they
    /// are the same legs (a way's never change); anything else is ours.
    private nonisolated static func deepMerge(_ ours: [String: Any], over theirs: [String: Any]) -> [String: Any] {
        theirs.merging(ours) { old, new in
            if let old = old as? [String: Any], let new = new as? [String: Any] {
                return deepMerge(new, over: old)
            }
            if let old = old as? [[String: Any]], let new = new as? [[String: Any]], new.allSatisfy({ $0["id"] is String }) {
                let byId = Dictionary(old.compactMap { item in (item["id"] as? String).map { ($0, item) } }) { first, _ in first }
                return new.map { item in deepMerge(item, over: byId[item["id"] as? String ?? ""] ?? [:]) }
            }
            if let old = old as? [[String: Any]], let new = new as? [[String: Any]], old.count == new.count,
               zip(old, new).allSatisfy(isSameLeg) {
                return zip(new, old).map { deepMerge($0, over: $1) }
            }
            return new
        }
    }

    /// Two stored legs between the same stops (legs have no ID of their own).
    private nonisolated static func isSameLeg(_ a: [String: Any], _ b: [String: Any]) -> Bool {
        func stop(_ leg: [String: Any], _ end: String) -> String? { (leg[end] as? [String: Any])?["id"] as? String }
        guard let from = stop(a, "from"), let to = stop(a, "to") else { return false }
        return from == stop(b, "from") && to == stop(b, "to")
    }

    private static func load(_ key: String, from defaults: UserDefaults) -> [SavedRoute] {
        guard let data = defaults.data(forKey: key),
              let entries = try? JSONDecoder().decode([SavedRoute].self, from: data) else {
            return []
        }
        return entries
    }
}
