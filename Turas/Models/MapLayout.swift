import CoreLocation
import MapKit

/// Where map markers go at the camera's scale, so they never pile up: stop
/// pins too close to tell apart become one dot (tapping it zooms in), names
/// show only close up and where they fit, and route stops thin out as the
/// map zooms out. Pure, so the views stay simple and the rules are tested.
enum MapLayout {
    /// Pins nearer than this on screen, in points, are one dot.
    static let pinSpacing: Double = 14
    /// Route stop dots are at least this far apart on screen.
    static let routeStopSpacing: Double = 24
    /// Names show at this scale (metres per point) and closer: bus stops
    /// only close up, stations (fewer, further apart) from the rail zoom.
    static func labelScale(for mode: TransportMode) -> Double {
        mode == .bus ? 1.2 : 8
    }
    /// Zoomed out past this, a route is just its line.
    static let routeStopScale: Double = 12
    /// A scale is rounded to a power of this, so small zooms keep the layout.
    private static let scaleStep: Double = 1.2

    /// One dot on the map: a stop, or stops too close to tell apart.
    struct PinGroup: Identifiable, Equatable {
        let pins: [HomeModel.MapPin]
        /// The middle of its stops.
        let coordinate: CLLocationCoordinate2D
        let showsLabel: Bool

        var id: String { pins.map(\.id).joined(separator: "+") }
        var isHighlighted: Bool { pins.contains { $0.isHighlighted } }

        static func == (a: PinGroup, b: PinGroup) -> Bool {
            a.pins == b.pins && a.showsLabel == b.showsLabel
        }
    }

    /// Metres per point across the map, in steps of 20%; nil before the map
    /// has a size.
    static func metresPerPoint(span: MKCoordinateSpan, latitude: Double, width: Double) -> Double? {
        guard width > 0, span.longitudeDelta > 0 else { return nil }
        let raw = span.longitudeDelta * 111_320 * cos(latitude * .pi / 180) / width
        return pow(scaleStep, (log(raw) / log(scaleStep)).rounded())
    }

    /// Bus stops show up to this scale; further out the 300 m circle is a
    /// speck and its stops a blot.
    static let busPinScale: Double = 6

    /// The scale beyond which a mode's pins (but never the open stop) are
    /// left off: bus stops are dense, stations sparse enough to keep.
    static func pinScaleLimit(for mode: TransportMode) -> Double? {
        mode == .bus ? busPinScale : nil
    }

    /// The dots for `pins` at `metresPerPoint` (nil: unknown, every pin
    /// alone and unnamed). The open stop comes first, alone and named; each
    /// other pin joins the first dot within `pinSpacing` of it. Beyond
    /// `hidingBeyond` metres per point only the open stop shows.
    static func pinGroups(_ pins: [HomeModel.MapPin], metresPerPoint: Double?, hidingBeyond limit: Double? = nil,
                          namingWithin labelScale: Double = labelScale(for: .bus)) -> [PinGroup] {
        var ordered = pins.filter(\.isHighlighted) + pins.filter { !$0.isHighlighted }
        if let limit, let scale = metresPerPoint, scale > limit {
            ordered = ordered.filter(\.isHighlighted)
        }
        guard let scale = metresPerPoint, let origin = ordered.first?.target.coordinate else {
            return ordered.map { PinGroup(pins: [$0], coordinate: $0.target.coordinate, showsLabel: $0.isHighlighted) }
        }
        let plane = Plane(origin: origin, metresPerPoint: scale)
        var groups: [(pins: [HomeModel.MapPin], anchor: CGPoint)] = []
        for pin in ordered {
            let point = plane.point(pin.target.coordinate)
            if !pin.isHighlighted,
               let index = groups.firstIndex(where: { !$0.pins[0].isHighlighted && $0.anchor.distance(to: point) < pinSpacing }) {
                groups[index].pins.append(pin)
            } else {
                groups.append(([pin], point))
            }
        }
        var labels: [CGRect] = []
        return groups.map { group in
            let coordinate = middle(of: group.pins.map(\.target.coordinate))
            var showsLabel = group.pins.count == 1 && (group.pins[0].isHighlighted || scale <= labelScale)
            if showsLabel {
                let rect = labelRect(name: group.pins[0].target.name, at: plane.point(coordinate))
                showsLabel = group.pins[0].isHighlighted || !labels.contains { $0.intersects(rect) }
                if showsLabel { labels.append(rect) }
            }
            return PinGroup(pins: group.pins, coordinate: coordinate, showsLabel: showsLabel)
        }
    }

    /// The route's stops to dot along its line: none zoomed right out, else
    /// those at least `routeStopSpacing` from the open stop and each other.
    static func routeStops(_ stops: [RouteStop], open: String?, metresPerPoint: Double?) -> [RouteStop] {
        guard let scale = metresPerPoint else { return stops.filter { $0.id != open } }
        guard scale <= routeStopScale, let origin = stops.first?.coordinate else { return [] }
        let plane = Plane(origin: origin, metresPerPoint: scale)
        var taken = stops.filter { $0.id == open }.map { plane.point($0.coordinate) }
        var kept: [RouteStop] = []
        for stop in stops where stop.id != open {
            let point = plane.point(stop.coordinate)
            guard !taken.contains(where: { $0.distance(to: point) < routeStopSpacing }) else { continue }
            taken.append(point)
            kept.append(stop)
        }
        return kept
    }

    /// The region to zoom to so a dot's stops come apart.
    static func region(spreading group: PinGroup) -> MKCoordinateRegion {
        let coordinates = group.pins.map(\.target.coordinate)
        let latitudes = coordinates.map(\.latitude), longitudes = coordinates.map(\.longitude)
        let height = (latitudes.max() ?? 0) - (latitudes.min() ?? 0)
        let width = (longitudes.max() ?? 0) - (longitudes.min() ?? 0)
        return MKCoordinateRegion(center: group.coordinate,
                                  span: MKCoordinateSpan(latitudeDelta: max(0.0012, height * 3), longitudeDelta: max(0.0012, width * 3)))
    }

    // MARK: - Geometry

    /// Where a name sits: centred under its dot.
    private static func labelRect(name: String, at point: CGPoint) -> CGRect {
        let width = max(40, Double(name.count) * 6.5 + 10)
        return CGRect(x: point.x - width / 2, y: point.y + 8, width: width, height: 16)
    }

    private static func middle(of coordinates: [CLLocationCoordinate2D]) -> CLLocationCoordinate2D {
        let count = Double(coordinates.count)
        return CLLocationCoordinate2D(latitude: coordinates.map(\.latitude).reduce(0, +) / count,
                                      longitude: coordinates.map(\.longitude).reduce(0, +) / count)
    }

    /// Screen points around an origin, y down; flat, as a city-sized map is.
    private struct Plane {
        let origin: CLLocationCoordinate2D
        let metresPerPoint: Double

        func point(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
            let metresPerDegree = 111_320.0
            let east = (coordinate.longitude - origin.longitude) * metresPerDegree * cos(origin.latitude * .pi / 180)
            let north = (coordinate.latitude - origin.latitude) * metresPerDegree
            return CGPoint(x: east / metresPerPoint, y: -north / metresPerPoint)
        }
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> Double {
        hypot(x - other.x, y - other.y)
    }
}
