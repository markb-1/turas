import CoreLocation
import MapKit
import XCTest
@testable import Turas

final class MapLayoutTests: XCTestCase {
    private let metre = 1 / 111_320.0
    private let collegeGreen = CLLocationCoordinate2D(latitude: 53.3441, longitude: -6.2595)

    /// A pin `east` and `north` metres from College Green.
    private func pin(_ id: String, east: Double = 0, north: Double = 0, highlighted: Bool = false) -> HomeModel.MapPin {
        let lat = collegeGreen.latitude + north * metre
        let lon = collegeGreen.longitude + east * metre / cos(collegeGreen.latitude * .pi / 180)
        return HomeModel.MapPin(target: StopTarget(id: id, name: "Stop \(id)", lat: lat, lon: lon, mode: .bus),
                                isHighlighted: highlighted)
    }

    func testPinsTooCloseToTellApartMergeUntilZoomedIn() {
        let pins = [pin("a"), pin("b", east: 10), pin("c", north: -12), pin("far", east: 300)]
        let out = MapLayout.pinGroups(pins, metresPerPoint: 2)
        XCTAssertEqual(out.map { $0.pins.map(\.id) }, [["a", "b", "c"], ["far"]], "5 pt apart is one dot")
        XCTAssertEqual(out[0].coordinate.latitude, (pins[0].target.lat + pins[1].target.lat + pins[2].target.lat) / 3, accuracy: 1e-9,
                       "drawn at their middle")
        XCTAssertEqual(MapLayout.pinGroups(pins, metresPerPoint: 0.3).count, 4, "30 pt apart, each its own")
    }

    func testTheOpenStopIsNeverMergedAway() {
        let pins = [pin("a"), pin("open", east: 5, highlighted: true), pin("b", east: 8)]
        let out = MapLayout.pinGroups(pins, metresPerPoint: 3)
        XCTAssertEqual(out.map { $0.pins.map(\.id) }, [["open"], ["a", "b"]])
        XCTAssertTrue(out[0].showsLabel, "and always named")
    }

    func testBusStopsGiveWayToTheMapWhenZoomedRightOut() {
        let pins = [pin("a"), pin("open", east: 500, highlighted: true)]
        XCTAssertEqual(MapLayout.pinGroups(pins, metresPerPoint: 8, hidingBeyond: 6).map(\.id), ["open"],
                       "the 300 m circle is a speck: only the open stop")
        XCTAssertEqual(MapLayout.pinGroups(pins, metresPerPoint: 5, hidingBeyond: 6).count, 2)
        XCTAssertEqual(MapLayout.pinGroups(pins, metresPerPoint: 8, hidingBeyond: nil).count, 2, "stations stay")
    }

    func testNamesShowCloseUpWhereTheyFit() {
        let pins = [pin("a"), pin("b", east: 12), pin("c", north: -200)]
        XCTAssertEqual(MapLayout.pinGroups(pins, metresPerPoint: 0.5).map(\.showsLabel), [true, false, true],
                       "b's name would sit on a's")
        XCTAssertEqual(MapLayout.pinGroups(pins, metresPerPoint: 3).map(\.showsLabel), [false, false], "too far out to read")
        XCTAssertEqual(MapLayout.pinGroups(pins, metresPerPoint: nil).map(\.showsLabel), [false, false, false], "scale unknown")
        XCTAssertEqual(MapLayout.pinGroups(pins, metresPerPoint: 3, namingWithin: MapLayout.labelScale(for: .train)).map(\.showsLabel),
                       [false, true], "stations are named from further out (a and b are one dot by then)")
    }

    func testRouteStopsThinOutAsTheMapZoomsOut() {
        // A stop every 200 m along the line, the open one in the middle.
        let stops = (0..<20).map { RouteStop(id: "\($0)", name: "\($0)", lat: collegeGreen.latitude, lon: collegeGreen.longitude + Double($0) * 0.003, seq: $0, t: 0) }
        XCTAssertEqual(MapLayout.routeStops(stops, open: "10", metresPerPoint: 2).count, 19, "close up, every stop but the open one (it has its own pin)")
        let thinned = MapLayout.routeStops(stops, open: "10", metresPerPoint: 20)
        XCTAssertEqual(thinned.count, 0, "zoomed right out, only the line")
        let middling = MapLayout.routeStops(stops, open: "11", metresPerPoint: 9)
        XCTAssertLessThan(middling.count, 20)
        XCTAssertGreaterThan(middling.count, 5)
        XCTAssertFalse(middling.contains { $0.id == "11" }, "the open stop has its own pin")
        XCTAssertFalse(middling.contains { $0.id == "10" || $0.id == "12" }, "nor do dots crowd it")
    }

    func testScaleIsMetresPerPointInSteps() throws {
        let span = MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)
        let scale = try XCTUnwrap(MapLayout.metresPerPoint(span: span, latitude: 53.34, width: 400))
        XCTAssertEqual(scale, 0.012 * 111_320 * cos(53.34 * .pi / 180) / 400, accuracy: scale * 0.11, "within a step")
        let nudged = MapLayout.metresPerPoint(span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.01201), latitude: 53.34, width: 400)
        XCTAssertEqual(nudged, scale, "a tiny zoom does not lay the pins out again")
        XCTAssertNil(MapLayout.metresPerPoint(span: span, latitude: 53.34, width: 0))
    }
}
