import CoreLocation
import Foundation

/// A simplified polyline for one direction of a route.
///
/// Decoded from the bundled `route_shapes.json`, which was pre-processed
/// from the static GTFS `shapes.txt` using Douglas-Peucker simplification.
/// Each shape typically has ~150-200 coordinate points.
struct RouteShape: Decodable, Sendable {
    let direction: Int          // 0 = outbound, 1 = inbound
    var to: [String]?           // where it ends: the last stop and, if different, the headsign
    let coordinates: [[Double]] // [[lat, lon], ...]

    /// Converts the raw [lat, lon] pairs to CLLocationCoordinate2D for MapKit.
    var clCoordinates: [CLLocationCoordinate2D] {
        coordinates.map {
            CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1])
        }
    }
}

extension [RouteShape] {
    /// How near a stop must be to a line for the line to pass it, in metres
    /// (a station's line can be a couple of hundred metres from its point).
    private static let passingDistance: Double = 300

    /// The line to draw for one route, direction and destination.
    ///
    /// A short name can have several lines, busiest first: two agencies'
    /// (Dublin's and Cork's 220), Irish Rail's, or the branches of one route.
    /// Of those passing the stop, the one ending at `headsign` wins (the same
    /// name, else a similar one), else the first; with none passing, the
    /// nearest to the stop.
    func line(direction: Int, to headsign: String?, passing stop: CLLocationCoordinate2D?) -> RouteShape? {
        let candidates = filter { $0.direction == direction }
        guard candidates.count > 1 else { return candidates.first }
        var passing = candidates
        if let stop {
            let measured = candidates.map { (shape: $0, metres: GeoUtils.distance(from: stop, toLine: $0.clCoordinates)) }
            passing = measured.filter { $0.metres <= Self.passingDistance }.map(\.shape)
            if passing.isEmpty { return measured.min { $0.metres < $1.metres }?.shape }
        }
        let matches = passing.map { shape in (shape.to ?? []).map { DestinationMatch($0, headsign ?? "") } }
        let index = matches.firstIndex { $0.contains(.same) } ?? matches.firstIndex { $0.contains(.partial) }
        return passing[index ?? 0]
    }
}

/// Whether two destination names mean the same place. The server, the Luas
/// forecasts and the timetable spell them differently: "LUAS Tallaght" and
/// "Tallaght", "Dublin Connolly" and "Connolly", "Bride's Glen" and "Brides Glen".
enum DestinationMatch {
    case same
    /// Every word of one is in the other.
    case partial
    case different

    init(_ one: String, _ other: String) {
        let (a, b) = (Self.words(one), Self.words(other))
        if a.isEmpty || b.isEmpty {
            self = .different
        } else if a == b {
            self = .same
        } else {
            self = a.isSubset(of: b) || b.isSubset(of: a) ? .partial : .different
        }
    }

    private static func words(_ name: String) -> Set<String> {
        let plain = name
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_IE"))
            .replacingOccurrences(of: "['\u{2019}]", with: "", options: .regularExpression)
        return Set(plain.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
    }
}
