import CoreLocation
import Foundation

/// A simplified polyline for one direction of a route.
///
/// Decoded from the bundled `route_shapes.json`, built from the static GTFS
/// `shapes.txt` by `scripts/build_bundled_data.py`: Douglas-Peucker
/// simplified to 2 m and stored as an encoded polyline (`line`).
struct RouteShape: Decodable, Sendable {
    let direction: Int          // 0 = outbound, 1 = inbound
    var to: [String]?           // where it ends: the last stop and, if different, the headsign
    let coordinates: [[Double]] // [[lat, lon], ...]

    init(direction: Int, to: [String]? = nil, coordinates: [[Double]]) {
        self.direction = direction
        self.to = to
        self.coordinates = coordinates
    }

    private enum CodingKeys: String, CodingKey {
        case direction, to, line
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        direction = try container.decode(Int.self, forKey: .direction)
        to = try container.decodeIfPresent([String].self, forKey: .to)
        coordinates = Self.decodeLine(try container.decode(String.self, forKey: .line))
    }

    /// Converts the raw [lat, lon] pairs to CLLocationCoordinate2D for MapKit.
    var clCoordinates: [CLLocationCoordinate2D] {
        coordinates.map {
            CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1])
        }
    }

    /// The [lat, lon] points of a line in Google's encoded polyline format
    /// (five decimal places, each value the difference from the last, in
    /// printable ASCII). The script's `decode_line` does the same.
    static func decodeLine(_ text: String) -> [[Double]] {
        var values: [Int] = []
        var value = 0, shift = 0
        for byte in text.utf8 {
            let chunk = Int(byte) - 63
            value |= (chunk & 0x1F) << shift
            shift += 5
            if chunk < 0x20 {
                values.append(value & 1 == 1 ? ~(value >> 1) : value >> 1)
                value = 0
                shift = 0
            }
        }
        var points: [[Double]] = []
        points.reserveCapacity(values.count / 2)
        var lat = 0, lon = 0
        var index = 0
        while index + 1 < values.count {
            lat += values[index]
            lon += values[index + 1]
            points.append([Double(lat) / 1e5, Double(lon) / 1e5])
            index += 2
        }
        return points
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
