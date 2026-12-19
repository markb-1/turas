import CoreLocation
import XCTest
@testable import Turas

/// The search answer's newer fields (routes that go there, merged stops),
/// which an older server leaves out, and the text the results show.
final class SearchResultsTests: XCTestCase {
    private func decode(_ json: String) throws -> SearchResponse {
        try ServerJSON.decoder.decode(SearchResponse.self, from: Data(json.utf8))
    }

    static let routeThereJSON = """
    {"name": "14", "agency_id": "1", "agency_name": "Dublin Bus", "mode": "bus", "direction": 0,
     "headsign": "Dundrum Luas Station", "headsigns": ["Dundrum Luas Station", "Dundrum Village"],
     "from": {"id": "8220DB000401", "name": "Dame Street", "lat": 53.3439, "lon": -6.263, "distance_m": 230},
     "to": {"id": "8220DB002826", "name": "Dundrum Luas"}}
    """

    func testRoutesThereDecode() throws {
        let response = try decode(#"{"stops": [], "routes": [], "routes_there": [\#(Self.routeThereJSON)]}"#)
        let route = try XCTUnwrap(response.routesThere?.first)
        XCTAssertEqual(route.ref, RouteRef(name: "14", agencyId: "1"))
        XCTAssertEqual(route.operatorLabel, "Dublin Bus")
        XCTAssertEqual(route.mode, .bus)
        XCTAssertEqual(route.direction, 0)
        XCTAssertEqual(route.headsign, "Dundrum Luas Station")
        XCTAssertEqual(route.headsigns, ["Dundrum Luas Station", "Dundrum Village"])
        XCTAssertEqual(route.from, RouteThereResult.FromStop(id: "8220DB000401", name: "Dame Street", lat: 53.3439, lon: -6.263, distanceMetres: 230))
        XCTAssertEqual(route.to, RouteThereResult.ToStop(id: "8220DB002826", name: "Dundrum Luas"))
        XCTAssertEqual(route.id, "1|14|0")
    }

    func testAnOlderServerHasNoRoutesThereAndUnmergedStops() throws {
        let response = try decode(#"{"stops": [{"id": "S1", "name": "Dundrum", "lat": 53.29, "lon": -6.24, "modes": ["luas"]}], "routes": []}"#)
        XCTAssertNil(response.routesThere, "absent, not empty: the routes section shows as it always did")
        XCTAssertEqual(response.stops.first?.stopIds, ["S1"])
    }

    func testStopIdsPutTheResultsOwnIdFirstOnce() throws {
        let response = try decode("""
        {"stops": [{"id": "B", "name": "Dundrum Luas", "lat": 53.29, "lon": -6.24, "modes": ["bus"], "stop_ids": ["A", "B", "C", "A", ""]}],
         "routes": [], "routes_there": []}
        """)
        XCTAssertEqual(response.stops.first?.stopIds, ["B", "A", "C"])
        XCTAssertEqual(response.routesThere, [])
    }

    func testARouteThereWithoutAHeadsignIsNamedByItsDestinationStop() throws {
        let response = try decode("""
        {"routes_there": [{"name": "Green", "agency_id": "10000", "mode": "luas", "direction": 1, "headsign": "",
          "from": {"id": "L1", "name": "Trinity", "lat": 53.34, "lon": -6.26, "distance_m": 120}, "to": {"id": "L2", "name": "Dundrum"}}]}
        """)
        let route = try XCTUnwrap(response.routesThere?.first)
        XCTAssertNil(route.headsign)
        XCTAssertEqual(route.headsigns, [])
        XCTAssertEqual(route.destination, "Dundrum")
        XCTAssertEqual(response.stops, [])
    }

    // MARK: - Row text

    private func routeThere(_ name: String = "14", agency: String = "1", agencyName: String? = "Dublin Bus", headsign: String? = "Dundrum Luas Station",
                            from: String = "Dame Street", metres: Int = 230) -> RouteThereResult {
        RouteThereResult(name: name, agencyId: agency, agencyName: agencyName, mode: .bus, direction: 0, headsign: headsign,
                         headsigns: headsign.map { [$0] } ?? [],
                         from: .init(id: "F", name: from, lat: 53.34, lon: -6.26, distanceMetres: metres), to: .init(id: "T", name: "Dundrum Luas"))
    }

    func testRouteThereRowText() {
        let route = routeThere()
        XCTAssertEqual(SearchResultsView.routeThereTitle(route), "towards Dundrum Luas Station")
        // 230 m at the app's walking speed (and road factor).
        XCTAssertEqual(SearchResultsView.routeThereSubtitle(route), "from Dame Street · \(GeoUtils.walkingMinutes(metres: 230)) min walk")
        XCTAssertEqual(SearchResultsView.routeThereSubtitle(routeThere(metres: 30)), "from Dame Street · 1 min walk")
    }

    func testRouteThereVoiceOverLabel() {
        let minutes = GeoUtils.walkingMinutes(metres: 230)
        XCTAssertEqual(SearchResultsView.routeThereLabel(routeThere(), showsOperator: false),
                       "Route 14 to Dundrum Luas Station, from Dame Street, \(minutes) minutes' walk")
        XCTAssertEqual(SearchResultsView.routeThereLabel(routeThere(metres: 30), showsOperator: true),
                       "Route 14, Dublin Bus, to Dundrum Luas Station, from Dame Street, 1 minute's walk")
        let train = RouteThereResult(name: "rail", agencyId: "IR", mode: .train, direction: 0, headsign: "Malahide",
                                     from: .init(id: "F", name: "Tara Street", lat: 53.34, lon: -6.25, distanceMetres: 350), to: .init(id: "T", name: "Malahide"))
        XCTAssertTrue(SearchResultsView.routeThereLabel(train, showsOperator: false).hasPrefix("Train to Malahide, from Tara Street"))
    }

    func testOperatorShowsOnlyWhenTwoAgenciesShareAName() {
        let shared = SearchResultsView.sharedRouteNames(
            routesThere: [routeThere("220", agency: "1"), routeThere("14", agency: "1")],
            routes: [RouteSearchResult(name: "220", agencyId: "2", agencyName: "Bus Éireann", mode: .bus)]
        )
        XCTAssertEqual(shared, ["220"])
        XCTAssertEqual(SearchResultsView.sharedRouteNames(routesThere: [routeThere("14"), routeThere("14")], routes: []), [],
                       "the same route twice (both directions) is one operator")
    }

    func testMergedStopRowText() {
        let centre = CLLocationCoordinate2D(latitude: 53.3441, longitude: -6.2595)
        let merged = StopSearchResult(id: "A", name: "Dundrum Luas", lat: 53.2925, lon: -6.2449, modes: [.bus], stopIds: ["A", "B", "C", "D"])
        XCTAssertEqual(SearchResultsView.stopSubtitle(merged, from: centre), "Bus · 4 stops · 5.8 km")
        XCTAssertEqual(SearchResultsView.stopLabel(merged, from: centre), "Stop, Dundrum Luas, Bus, 4 stops, 5.8 kilometres")
        let single = StopSearchResult(id: "A", name: "Dundrum", lat: 53.2925, lon: -6.2449, modes: [.luas])
        XCTAssertEqual(SearchResultsView.stopSubtitle(single, from: centre), "Luas · 5.8 km")
        let platforms = StopSearchResult(id: "A", name: "Dundrum", lat: 53.2925, lon: -6.2449, modes: [.luas], stopIds: ["A", "B"])
        XCTAssertEqual(SearchResultsView.stopSubtitle(platforms, from: centre), "Luas · 5.8 km", "a station's platforms are not counted")
    }

    // MARK: - Folding, as the server does

    func testFoldMatchesTheServersNormalisedNames() {
        XCTAssertEqual(SearchText.fold("Dún Laoghaire"), "dun laoghaire")
        XCTAssertEqual(SearchText.fold("DÚN  LAOGHAIRE (Mallin)"), "dun laoghaire mallin")
        XCTAssertEqual(SearchText.fold("St. Stephen's Green"), "st stephens green")
        XCTAssertEqual(SearchText.fold("O’Connell St"), "oconnell st")
        XCTAssertEqual(SearchText.fold("  39A "), "39a")
        XCTAssertEqual(SearchText.fold("--  ()"), "")
    }
}
