import Combine
import CoreLocation
import Foundation
import os

/// "Then…" in route focus: joins the route to the next ones the user takes,
/// a leg at a time, into a saved journey (or another way to one).
///
/// Where do you get off? (the leg's stops after the boarding one), then
/// take… (the buses leaving within 300 m of that stop and the trams and
/// trains within 400 m, in the next 90 minutes, saved routes first), and again for a third leg; then save under a name. No planner:
/// only what the user picks.
@MainActor
final class JourneyBuilderModel: ObservableObject {
    /// A leg chosen up to where it is left.
    struct PendingLeg: Hashable, Sendable {
        let route: RouteRef
        let mode: TransportMode
        let direction: Int
        let destinations: [String]
        let from: SavedPlace

        func leg(to: SavedPlace) -> Journey.Leg {
            Journey.Leg(route: route, mode: mode, direction: direction, destinations: destinations, from: from, to: to)
        }
    }

    enum Step: Equatable {
        /// Where do you get off the pending leg?
        case getOff
        /// Then take… from near the last leg's stop.
        case thenTake
        /// Name it and save, or go on to a third leg.
        case save
    }

    /// A stop the pending leg can be left at.
    struct StopChoice: Identifiable, Equatable {
        let stop: RouteStop
        var id: String { stop.id }
    }

    /// A route leaving near the last leg's stop.
    struct RouteChoice: Identifiable, Equatable {
        let departure: NearbyDeparture
        let mode: TransportMode
        let stop: DepartureStop
        /// Metres from the stop the last leg is left at.
        let metres: Int
        /// The route is saved at this stop.
        let isSaved: Bool
        var id: String { "\(mode.rawValue)|\(departure.id)|\(stop.id)" }
    }

    /// A change happens within this of the stop left.
    nonisolated static let changeRadius: Double = 400
    nonisolated static let maxLegs = 3
    /// What `/nearby` searches: buses within 300 m, and `changeRadius` of its 800 m for the rest.
    nonisolated static let nothingFound = "Nothing leaving in the next 90 min: no buses within 300 m, no trams or trains within 400 m."

    @Published private(set) var step: Step = .getOff
    /// The legs chosen so far, each with where it is left.
    @Published private(set) var legs: [Journey.Leg] = []
    @Published private(set) var pending: PendingLeg?
    @Published private(set) var stopChoices: [StopChoice] = []
    @Published private(set) var routeChoices: [RouteChoice] = []
    @Published private(set) var isLoading = false
    @Published private(set) var failure: String?
    /// The name to save under; "To <last stop>" until the user types.
    @Published var name = ""
    /// Save as another way to `existing` (on by default when there is one).
    @Published var addsToExisting = false

    private let nearby: NearbySource
    private let loadStops: @Sendable (RouteRef, Int) async -> [RouteStop]
    private let stations: StationStore
    private let store: FavouritesStore
    private var history: [(Step, [Journey.Leg], PendingLeg?, [StopChoice], [RouteChoice])] = []
    private var cancellables: Set<AnyCancellable> = []
    /// Counts the loads begun or left behind: an answer to an earlier one is dropped.
    private var load = 0

    private static let logger = Logger(subsystem: "com.turas", category: "JourneyBuilderModel")

    init(start: PendingLeg, stopsAfter: [RouteStop], nearby: NearbySource,
         loadStops: @escaping @Sendable (RouteRef, Int) async -> [RouteStop], stations: StationStore, store: FavouritesStore) {
        self.pending = start
        self.nearby = nearby
        self.loadStops = loadStops
        self.stations = stations
        self.store = store
        // The station icons come as the lists load.
        stations.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        stations.load(.luas)
        stations.load(.train)
        stopChoices = stopsAfter.map(StopChoice.init)
    }

    /// The Luas or rail station within 400 m of a stop the pending leg can
    /// be left at, of another mode than the leg's: a place to change.
    func changeStation(near stop: RouteStop) -> TransportMode? {
        [TransportMode.luas, .train].first { mode in
            mode != pending?.mode && (stations.stations(for: mode) ?? []).contains {
                Self.metres(stop.place, SavedPlace(id: $0.id, name: $0.name, lat: $0.lat, lon: $0.lon)) <= Self.changeRadius
            }
        }
    }

    /// The step's question.
    var title: String {
        switch step {
        case .getOff: return "Where do you get off?"
        case .thenTake: return "Then take…"
        case .save: return "Save journey"
        }
    }

    var canGoBack: Bool { !history.isEmpty }
    var canAddLeg: Bool { legs.count < Self.maxLegs }

    /// A saved journey ending within 400 m of where this one does: the new
    /// legs can be another way to it.
    var existing: Journey? {
        guard let end = legs.last?.to else { return nil }
        return store.saved.journeys.first { journey in
            journey.ways.contains { way in
                guard let last = way.legs.last?.to else { return false }
                return Self.metres(last, end) <= Self.changeRadius
            }
        }
    }

    // MARK: - Steps

    /// Gets off the pending leg at `stop`: the leg is done. After the first,
    /// what to take next; after that, save or go on to a third.
    func getOff(at choice: StopChoice) async {
        guard let pending else { return }
        remember()
        legs.append(pending.leg(to: choice.stop.place))
        self.pending = nil
        stopChoices = []
        name = "To \(choice.stop.name)"
        addsToExisting = existing != nil
        if legs.count < 2 {
            await showRoutes()
        } else {
            step = .save
        }
    }

    /// "Then…" on the save step: what leaves near the last stop, every mode.
    func then() async {
        guard canAddLeg else { return }
        remember()
        await showRoutes()
    }

    private func showRoutes() async {
        guard let last = legs.last?.to else { return }
        step = .thenTake
        routeChoices = []
        await loadRoutes(near: last)
    }

    /// Loads the routes leaving near `place`: one /nearby per mode, at once.
    /// A mode that fails is left out; with nothing from the others that is
    /// a failure (Retry), not "nothing leaving".
    func loadRoutes(near place: SavedPlace) async {
        let load = beginLoad()
        failure = nil
        let source = nearby
        let results = await withTaskGroup(of: (TransportMode, Result<NearbyResponse, Error>).self) { group in
            for mode in TransportMode.allCases {
                group.addTask {
                    do { return (mode, .success(try await source.fetchNearby(lat: place.lat, lon: place.lon, mode: mode))) } catch { return (mode, .failure(error)) }
                }
            }
            var results: [(TransportMode, Result<NearbyResponse, Error>)] = []
            for await result in group { results.append(result) }
            return results
        }
        guard load == self.load else { return }
        isLoading = false
        var choices: [RouteChoice] = []
        var errors: [Error] = []
        for (mode, result) in results {
            switch result {
            case .success(let response):
                for departure in response.departures {
                    guard let stop = response.stop(withId: departure.stopId) else { continue }
                    let metres = Self.metres(place, SavedPlace(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon))
                    guard metres <= Self.changeRadius, !isSameAsLastLeg(departure, mode: mode) else { continue }
                    choices.append(RouteChoice(departure: departure, mode: mode, stop: stop, metres: Int(metres.rounded()),
                                               isSaved: isSaved(departure, mode: mode, at: stop.id)))
                }
            case .failure(let error):
                errors.append(error)
            }
        }
        if choices.isEmpty, let error = errors.first {
            Self.logger.error("Then… routes failed: \(error.localizedDescription)")
            failure = ServerErrorText.message(for: error)
        }
        routeChoices = choices.sorted { a, b in
            if a.isSaved != b.isSaved { return a.isSaved }
            if a.metres != b.metres { return a.metres < b.metres }
            return (a.departure.firstTime?.at ?? .distantFuture) < (b.departure.firstTime?.at ?? .distantFuture)
        }
    }

    /// Takes a route from near the last stop: it is the pending leg, and its
    /// stops after the one it leaves from are where to get off.
    func take(_ choice: RouteChoice) async {
        remember()
        let from = SavedPlace(id: choice.stop.id, name: choice.stop.name, lat: choice.stop.lat, lon: choice.stop.lon)
        let leg = PendingLeg(route: choice.departure.routeRef, mode: choice.mode, direction: choice.departure.direction,
                             destinations: choice.mode == .bus ? [choice.departure.headsign].compactMap { $0 } : [], from: from)
        pending = leg
        step = .getOff
        stopChoices = []
        let load = beginLoad()
        let stops = await loadStops(leg.route, leg.direction)
        guard load == self.load else { return } // gone back, or another route taken
        isLoading = false
        stopChoices = Self.stops(stops, after: from).map(StopChoice.init)
    }

    /// One step back: the last choice undone.
    func back() {
        guard let (step, legs, pending, stopChoices, routeChoices) = history.popLast() else { return }
        self.step = step
        self.legs = legs
        self.pending = pending
        self.stopChoices = stopChoices
        self.routeChoices = routeChoices
        failure = nil
        load += 1 // whatever is on its way belongs to the step left
        isLoading = false
    }

    /// The way as chosen, with the default walks between legs.
    var way: Journey.Way? {
        guard legs.count >= 2 else { return nil }
        let walks = zip(legs, legs.dropFirst()).map { Journey.defaultWalk(from: $0.to, to: $1.from) }
        return Journey.Way(legs: legs, walks: walks)
    }

    /// Saves the way: as another way to `existing`, or a new journey under
    /// `name`. Returns the journey it is in.
    @discardableResult
    func save() -> Journey? {
        guard let way else { return nil }
        if addsToExisting, let existing {
            store.add(way, to: existing.id)
            return store.journey(id: existing.id)
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let journey = Journey(name: trimmed.isEmpty ? "To \(legs.last?.to.name ?? "")" : trimmed, ways: [way])
        store.save(journey)
        return journey
    }

    // MARK: - Private

    private func beginLoad() -> Int {
        load += 1
        isLoading = true
        return load
    }

    private func remember() {
        history.append((step, legs, pending, stopChoices, routeChoices))
    }

    /// The route just ridden, going on from its own stop, is not a change.
    private func isSameAsLastLeg(_ departure: NearbyDeparture, mode: TransportMode) -> Bool {
        guard let last = legs.last else { return false }
        return last.mode == mode && last.route == departure.routeRef && last.direction == departure.direction
    }

    private func isSaved(_ departure: NearbyDeparture, mode: TransportMode, at stopId: String) -> Bool {
        store.saved.routes.contains {
            $0.mode == mode && $0.route.name == departure.route && $0.direction == departure.direction && $0.stop.id == stopId
        }
    }

    /// The stops after `from` on a route: from its place in the list, or
    /// (a Luas platform the list names differently) the nearest stop's.
    nonisolated static func stops(_ stops: [RouteStop], after from: SavedPlace) -> [RouteStop] {
        let index = stops.firstIndex { $0.id == from.id } ?? stops.indices.min { a, b in
            metres(from, stops[a].place) < metres(from, stops[b].place)
        }
        guard let index else { return [] }
        return Array(stops[(index + 1)...])
    }

    nonisolated static func metres(_ a: SavedPlace, _ b: SavedPlace) -> Double {
        GeoUtils.straightLineDistance(lat1: a.lat, lon1: a.lon, lat2: b.lat, lon2: b.lon)
    }
}

extension RouteStop {
    var place: SavedPlace { SavedPlace(id: id, name: name, lat: lat, lon: lon) }
}
