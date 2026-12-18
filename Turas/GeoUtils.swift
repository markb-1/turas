import CoreLocation
import Foundation

/// Shared geographic utility functions.
enum GeoUtils {
    /// Multiplier to approximate road distance from straight-line distance.
    static let roadFactor: Double = 1.3

    /// Walking speed: ~5 km/h.
    static let walkingSpeedMps: Double = 1.33

    /// Minutes to walk a straight-line distance, via the road factor. Never
    /// less than one.
    static func walkingMinutes(metres: Double) -> Int {
        let seconds = metres * roadFactor / walkingSpeedMps
        return max(1, Int(seconds / 60))
    }

    /// Equirectangular distance approximation in metres (accurate for short distances like Dublin).
    static func straightLineDistance(
        lat1: Double, lon1: Double,
        lat2: Double, lon2: Double
    ) -> Double {
        let R = 6_371_000.0 // Earth radius in metres
        let dLat = (lat2 - lat1) * .pi / 180
        let dLon = (lon2 - lon1) * .pi / 180
        let avgLat = (lat1 + lat2) / 2 * .pi / 180
        let x = dLon * cos(avgLat)
        let y = dLat
        return R * sqrt(x * x + y * y)
    }

    /// Metres from a point to the nearest part of a line (not just its
    /// vertices); infinite for an empty line. Flat-earth around the point,
    /// so accurate where it matters, close to it.
    static func distance(from point: CLLocationCoordinate2D, toLine line: [CLLocationCoordinate2D]) -> Double {
        let metresPerDegree = 6_371_000.0 * .pi / 180
        let east = metresPerDegree * cos(point.latitude * .pi / 180)
        let flat = line.map { (x: ($0.longitude - point.longitude) * east, y: ($0.latitude - point.latitude) * metresPerDegree) }
        guard let first = flat.first else { return .infinity }
        var nearest = hypot(first.x, first.y)
        for (a, b) in zip(flat, flat.dropFirst()) {
            let (dx, dy) = (b.x - a.x, b.y - a.y)
            let lengthSquared = dx * dx + dy * dy
            let along = lengthSquared > 0 ? min(1, max(0, -(a.x * dx + a.y * dy) / lengthSquared)) : 0
            nearest = min(nearest, hypot(a.x + along * dx, a.y + along * dy))
        }
        return nearest
    }

    /// Where a point lies along a line: metres from the line's start to the
    /// nearest place on it, and metres off it there. Flat-earth around the
    /// line's start (fine for a city's worth of line); nil for an empty line.
    static func position(of point: CLLocationCoordinate2D, along line: [CLLocationCoordinate2D]) -> (along: Double, offset: Double)? {
        guard let origin = line.first else { return nil }
        let metresPerDegree = 6_371_000.0 * .pi / 180
        let east = metresPerDegree * cos(origin.latitude * .pi / 180)
        func flat(_ c: CLLocationCoordinate2D) -> (x: Double, y: Double) {
            ((c.longitude - origin.longitude) * east, (c.latitude - origin.latitude) * metresPerDegree)
        }
        let p = flat(point)
        var best = (along: 0.0, offset: hypot(p.x, p.y))
        var start = 0.0
        var a = flat(origin)
        for next in line.dropFirst() {
            let b = flat(next)
            let (dx, dy) = (b.x - a.x, b.y - a.y)
            let length = hypot(dx, dy)
            if length > 0 {
                let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / (length * length)))
                let offset = hypot(a.x + t * dx - p.x, a.y + t * dy - p.y)
                if offset < best.offset { best = (start + t * length, offset) }
            }
            start += length
            a = b
        }
        return best
    }

    /// Eight-point compass name ("north", "south-east", ...) for a bearing
    /// in degrees clockwise from north.
    static func compassDirection(forBearing bearing: Double) -> String {
        let names = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]
        let normalized = (bearing.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let index = Int((normalized + 22.5) / 45) % names.count
        return names[index]
    }
}
