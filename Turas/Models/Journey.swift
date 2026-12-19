import CoreLocation
import Foundation

/// A saved journey: one or more ways to the same place, each 2-3 legs the
/// user chose ("Then…" in route focus). Stored in the saved document's
/// `journeys` key. No planner: only the legs the user picked.
struct Journey: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    var ways: [Way]

    init(id: String = UUID().uuidString, name: String, ways: [Way]) {
        self.id = id
        self.name = name
        self.ways = ways
    }

    /// One way there: its legs in order and the walks between them.
    struct Way: Codable, Hashable, Identifiable, Sendable {
        let id: String
        let legs: [Leg]
        /// Seconds to walk from leg i's stop to leg i + 1's: one fewer than legs.
        var walks: [Int]
        /// Seconds from home (or wherever the user starts) to leg 1's stop,
        /// used when the user's location is unknown or over 2 km away.
        var walkToStart: Int?

        init(id: String = UUID().uuidString, legs: [Leg], walks: [Int], walkToStart: Int? = nil) {
            self.id = id
            self.legs = legs
            self.walks = walks
            self.walkToStart = walkToStart
        }

        /// "via Dundrum Luas": where the first change is.
        var label: String {
            legs.count > 1 ? "via \(legs[0].to.name)" : legs.first.map { "from \($0.from.name)" } ?? ""
        }

        /// The walk after leg `index`, in seconds.
        func walk(after index: Int) -> Int {
            walks.indices.contains(index) ? walks[index] : 0
        }

        /// The planner's view of this way.
        var plannerWalks: [TimeInterval] { walks.map(TimeInterval.init) }
    }

    /// One ride: a route and direction from one stop to a later one. Every
    /// trip `/rides` lists reaches `to`, so the rides are not narrowed;
    /// `destinations` (those that reach it) narrow route focus's times.
    struct Leg: Codable, Hashable, Sendable {
        let route: RouteRef
        let mode: TransportMode
        let direction: Int
        let destinations: [String]
        let from: SavedPlace
        let to: SavedPlace

        /// The `/rides` query: two ways sharing a leg share its answer.
        var key: String {
            [mode.rawValue, route.agencyId ?? "", route.name, String(direction), from.id, to.id].joined(separator: "|")
        }

        /// Route focus at the boarding stop, narrowed to the leg's destinations.
        var focusTarget: RouteFocusTarget {
            var target = RouteFocusTarget(route: route, mode: mode, direction: direction, headsign: destinations.first,
                                          stop: FocusStop(id: from.id, name: from.name, lat: from.lat, lon: from.lon))
            target.destinations = destinations
            target.listsAll = destinations.isEmpty
            return target
        }
    }

    /// The default walk between two stops: straight line × 1.3 at 1.2 m/s,
    /// plus a minute to find the stop, rounded up to a minute.
    static func defaultWalk(from a: SavedPlace, to b: SavedPlace) -> Int {
        let metres = GeoUtils.straightLineDistance(lat1: a.lat, lon1: a.lon, lat2: b.lat, lon2: b.lon)
        let seconds = metres * GeoUtils.roadFactor / 1.2 + 60
        return Int((seconds / 60).rounded(.up)) * 60
    }

    /// Walks the user can choose between legs: 0 to 15 minutes.
    static let walkRange = 0...(15 * 60)
}
