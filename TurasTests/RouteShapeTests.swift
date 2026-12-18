import CoreLocation
import XCTest
@testable import Turas

final class RouteShapeTests: XCTestCase {
    private let townStop = CLLocationCoordinate2D(latitude: 53.3441, longitude: -6.2595)

    private func shape(_ to: String, _ coordinates: [[Double]]) -> RouteShape {
        RouteShape(direction: 0, to: [to], coordinates: coordinates)
    }

    // MARK: - Destinations

    func testDestinationSpellings() {
        func match(_ lineEnd: String, _ headsign: String) -> DestinationMatch { DestinationMatch(lineEnd, headsign) }
        XCTAssertEqual(match("Tallaght", "Tallaght"), .same)
        XCTAssertEqual(match("Brides Glen", "Bride\u{2019}s Glen"), .same, "apostrophes")
        XCTAssertEqual(match("D\u{FA}n Laoghaire", "DUN LAOGHAIRE"), .same, "accents and case")
        XCTAssertEqual(match("Tallaght", "LUAS Tallaght"), .partial)
        XCTAssertEqual(match("Connolly", "Dublin Connolly"), .partial)
        XCTAssertEqual(match("Cork (Kent)", "Cork"), .partial)
        XCTAssertEqual(match("Limerick Junction", "Limerick (Colbert)"), .different)
        XCTAssertEqual(match("Saggart", "Tallaght"), .different)
        XCTAssertEqual(match("Corkagh", "Cork"), .different, "whole words only")
        XCTAssertEqual(match("Saggart", ""), .different)
    }

    // MARK: - Choosing a line

    func testLineGoesWhereTheHeaderSays() {
        let junction = shape("Limerick Junction", [[53.3441, -6.27], [53.3441, -6.25]])
        let colbert = shape("Limerick (Colbert)", [[53.3441, -6.27], [53.3441, -6.24]])
        let lines = [junction, colbert]
        XCTAssertEqual(lines.line(direction: 0, to: "Limerick (Colbert)", passing: townStop)?.to, colbert.to)
        XCTAssertEqual(lines.line(direction: 0, to: "Limerick", passing: townStop)?.to, junction.to, "either fits: the busiest")
        XCTAssertEqual(lines.line(direction: 0, to: "Thurles", passing: townStop)?.to, junction.to, "neither: the busiest passing the stop")
        XCTAssertEqual(lines.line(direction: 0, to: nil, passing: townStop)?.to, junction.to)
        XCTAssertNil(lines.line(direction: 1, to: "Limerick", passing: townStop))
    }

    /// Two agencies share a short name (220, ...): the stop decides, even
    /// when the other agency's line ends at a place of the same name.
    func testLineMustPassTheStopBeforeItsDestinationCounts() {
        let cork = shape("City Centre", [[51.8987, -8.4747], [51.8767, -8.6470]])
        let dublin = shape("Mulhuddart", [[53.3441, -6.2595], [53.4000, -6.4000]])
        XCTAssertEqual([cork, dublin].line(direction: 0, to: "City Centre", passing: townStop)?.to, dublin.to)
        let nearCork = CLLocationCoordinate2D(latitude: 51.91, longitude: -8.50)
        XCTAssertEqual([dublin, cork].line(direction: 0, to: "Mulhuddart", passing: nearCork)?.to, cork.to, "none passes: the nearest")
        XCTAssertEqual([cork, dublin].line(direction: 0, to: "Mulhuddart", passing: nil)?.to, dublin.to, "no stop: the destination alone")
    }

    /// Lines sharing a station: the busiest wins, not whichever is metres nearer.
    func testBusiestLinePassingTheStopWins() {
        let busiest = shape("A", [[53.3450, -6.2700], [53.3450, -6.2500]]) // 100 m north
        let nearer = shape("B", [[53.3441, -6.2700], [53.3441, -6.2500]])
        XCTAssertEqual([busiest, nearer].line(direction: 0, to: nil, passing: townStop)?.to, busiest.to)
    }

    // MARK: - Decoding

    func testDecodesAnEncodedLine() throws {
        let json = #"{"direction":1,"to":["UCD"],"line":"_p~iF~ps|U_ulLnnqC_mqNvxq`@"}"#
        let shape = try JSONDecoder().decode(RouteShape.self, from: Data(json.utf8))
        XCTAssertEqual(shape.direction, 1)
        XCTAssertEqual(shape.to, ["UCD"])
        XCTAssertEqual(shape.coordinates, [[38.5, -120.2], [40.7, -120.95], [43.252, -126.453]])
    }

    func testDecodesNegativeAndZeroSteps() {
        XCTAssertEqual(RouteShape.decodeLine("??"), [[0, 0]])
        XCTAssertEqual(RouteShape.decodeLine(""), [])
        XCTAssertEqual(RouteShape.decodeLine("_p~iF~ps|U_p~iF").count, 1, "a dangling latitude is dropped")
    }

    // MARK: - The bundled data

    /// The 39A follows the quays: eastbound on the north side past Bachelors
    /// Walk, westbound on the south past Aston Quay (16 m simplification cut
    /// across the river).
    func testBundled39AKeepsToItsSideOfTheRiver() async throws {
        let shapes = await RouteShapeService().shapes(for: "39A")
        let bachelorsWalk = CLLocationCoordinate2D(latitude: 53.34703, longitude: -6.26167)
        let astonQuay = CLLocationCoordinate2D(latitude: 53.34633, longitude: -6.26144)
        let toUCD = try XCTUnwrap(shapes.line(direction: 1, to: "UCD", passing: bachelorsWalk))
        let toOngar = try XCTUnwrap(shapes.line(direction: 0, to: "Ongar", passing: astonQuay))
        XCTAssertLessThan(GeoUtils.distance(from: bachelorsWalk, toLine: toUCD.clCoordinates), 12)
        XCTAssertLessThan(GeoUtils.distance(from: astonQuay, toLine: toOngar.clCoordinates), 12)
        XCTAssertGreaterThan(GeoUtils.distance(from: astonQuay, toLine: toUCD.clCoordinates), 30, "across the river")
        XCTAssertGreaterThan(toUCD.coordinates.count, 300, "detailed enough to follow the streets")
    }


    func testBundledBranchesAndMainLines() async throws {
        let shapes = RouteShapeService()
        let jervis = CLLocationCoordinate2D(latitude: 53.3477, longitude: -6.2654)
        let pearse = CLLocationCoordinate2D(latitude: 53.3433, longitude: -6.2483)
        let heuston = CLLocationCoordinate2D(latitude: 53.3464, longitude: -6.2927)
        let westport = CLLocationCoordinate2D(latitude: 53.7955, longitude: -9.5085)
        let cases: [(String, Int, String, CLLocationCoordinate2D, end: [Double])] = [
            ("Red", 0, "LUAS Tallaght", jervis, [53.2875, -6.3746]),
            ("Red", 0, "Saggart", jervis, [53.2847, -6.4378]),
            ("DART", 0, "Howth", pearse, [53.3891, -6.0740]),
            ("DART", 0, "Malahide", pearse, [53.4509, -6.1564]),
            ("rail", 0, "Westport", heuston, [53.7955, -9.5085]),
            ("rail", 1, "Dublin Heuston", westport, [53.3464, -6.2927]),
        ]
        for (route, direction, headsign, stop, end) in cases {
            let line = await shapes.shapes(for: route).line(direction: direction, to: headsign, passing: stop)
            let last = try XCTUnwrap(line?.coordinates.last)
            XCTAssertLessThan(GeoUtils.straightLineDistance(lat1: last[0], lon1: last[1], lat2: end[0], lon2: end[1]), 500, "\(route) to \(headsign)")
            XCTAssertLessThan(GeoUtils.distance(from: stop, toLine: line?.clCoordinates ?? []), 300, "\(route) to \(headsign) passes the stop")
        }
    }

    func testBundledStopsListEachStopOnce() async {
        let stops = await RouteStopService().stops(for: "Red", direction: 0)
        XCTAssertEqual(Set(stops.map(\.id)).count, stops.count)
        XCTAssertTrue(Set(["Tallaght", "Saggart"]).isSubset(of: stops.map(\.name)))
    }
}
