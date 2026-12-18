import Foundation
import os

/// Route shape polylines from the bundled route_shapes.json (~1.3 MB of
/// encoded polylines).
///
/// An actor, so the JSON is decoded on the actor's executor rather than the
/// main thread. The file is read once, on first use or on `preload()`; a
/// route's lines are decoded the first time they are asked for, so the
/// ~350,000 points of every route never sit in memory at once.
actor RouteShapeService {
    private static let logger = Logger(subsystem: "com.turas", category: "RouteShapeService")
    private var encodedByRoute: [String: [EncodedShape]]?
    private var shapesByRoute: [String: [RouteShape]]

    /// - Parameter shapes: decoded shapes keyed by route short name. Pass nil
    ///   (the default) to load the bundled file lazily; tests inject data.
    init(shapes: [String: [RouteShape]]? = nil) {
        self.shapesByRoute = shapes ?? [:]
        self.encodedByRoute = shapes == nil ? nil : [:]
    }

    /// Reads the bundled file now so the first route tap does not wait for it.
    func preload() {
        _ = encoded()
    }

    /// Returns the polyline shapes for a route short name (e.g. "39A").
    /// Returns an empty array if the route has no shape data.
    func shapes(for routeName: String) -> [RouteShape] {
        if let shapes = shapesByRoute[routeName] {
            return shapes
        }
        let shapes = (encoded()[routeName] ?? []).map(\.shape)
        shapesByRoute[routeName] = shapes
        return shapes
    }

    private func encoded() -> [String: [EncodedShape]] {
        if let encodedByRoute {
            return encodedByRoute
        }
        let decoded = Self.decodeBundledShapes()
        encodedByRoute = decoded
        return decoded
    }

    /// The bundled file, each line still encoded.
    private static func decodeBundledShapes() -> [String: [EncodedShape]] {
        guard let url = Bundle.main.url(forResource: "route_shapes", withExtension: "json") else {
            logger.warning("route_shapes.json not found in bundle")
            return [:]
        }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode([String: [EncodedShape]].self, from: data)
        } catch {
            logger.warning("Failed to decode route_shapes.json: \(error.localizedDescription)")
            return [:]
        }
    }

    /// One line of the file, its points not yet decoded.
    struct EncodedShape: Decodable, Sendable {
        let direction: Int
        let to: [String]?
        let line: String

        var shape: RouteShape {
            RouteShape(direction: direction, to: to, coordinates: RouteShape.decodeLine(line))
        }
    }
}
