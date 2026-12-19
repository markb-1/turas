import XCTest
@testable import Turas

/// Decodes the golden JSON produced by the server's TestContractFixtures
/// (turas-server/testdata/contract). The files in Fixtures/ must stay
/// byte-identical to the server's copies.
final class ContractFixtureTests: XCTestCase {
    private let elevenUTC = Date(timeIntervalSince1970: 1_791_630_000) // 2026-10-10T11:00:00Z

    func testVehicles() throws {
        let vehicles = try ServerJSON.decoder.decode([ServerVehicle].self, from: Fixture.data("vehicles"))
            .map(\.vehicle)
        XCTAssertEqual(vehicles.count, 2)

        let bus = vehicles[0]
        XCTAssertEqual(bus.id, "V1234")
        XCTAssertEqual(bus.tripId, "5249_12345_1_0")
        XCTAssertEqual(bus.routeId, "39A")
        XCTAssertEqual(bus.agencyId, "5249")
        XCTAssertEqual(bus.headsign, "Ongar")
        XCTAssertEqual(bus.direction, 0)
        XCTAssertEqual(bus.latitude, 53.349806, accuracy: 1e-9)
        XCTAssertEqual(bus.longitude, -6.26031, accuracy: 1e-9)
        XCTAssertEqual(bus.bearing, 147.5)
        XCTAssertEqual(bus.timestamp, elevenUTC)
        XCTAssertEqual(bus.mode, .bus)

        let train = vehicles[1]
        XCTAssertEqual(train.id, "E250")
        XCTAssertEqual(train.routeId, "DART")
        XCTAssertEqual(train.agencyId, "5422")
        XCTAssertEqual(train.direction, 1)
        XCTAssertNil(train.headsign, "omitted when empty")
        XCTAssertNil(train.bearing, "omitted when unknown")
        XCTAssertEqual(train.mode, .train)
    }

    func testArrivals() throws {
        let arrivals = try ServerJSON.decoder.decode([ServerStopArrival].self, from: Fixture.data("arrivals"))
            .map(\.stopArrival)
        XCTAssertEqual(arrivals.count, 3)

        XCTAssertEqual(arrivals[0], StopArrival(
            id: "5249_12345_1_0", routeId: "39A", headsign: "Ongar", delay: 120,
            predictedArrival: elevenUTC.addingTimeInterval(4 * 60), isLive: true, isCancelled: false,
            reportedSource: .live
        ))
        XCTAssertEqual(arrivals[1].reportedSource, .timetable)
        XCTAssertNil(arrivals[2].reportedSource, "optional on the wire")
        XCTAssertEqual(arrivals[2].source, .timetable, "is_live decides without it")
        XCTAssertFalse(arrivals[1].isLive, "scheduled (ghost) arrival")
        XCTAssertEqual(arrivals[1].predictedArrival, elevenUTC.addingTimeInterval(19 * 60))
        XCTAssertTrue(arrivals[2].isCancelled)
        XCTAssertNil(arrivals[2].headsign)
        XCTAssertEqual(arrivals[2].predictedArrival, elevenUTC.addingTimeInterval(34 * 60))
    }

    func testRoutes() throws {
        let routes = try ServerJSON.decoder.decode([TransitRoute].self, from: Fixture.data("routes"))
        XCTAssertEqual(routes.count, 3)

        XCTAssertEqual(routes[0], TransitRoute(
            name: "220", agencyId: "5249", agencyName: "Dublin Bus",
            headsignOutbound: "Lady's Well", headsignInbound: "Ballymun", directions: [0, 1]
        ))
        XCTAssertEqual(routes[1].agencyName, "Bus Éireann")
        XCTAssertNil(routes[1].headsignInbound, "omitted when empty")
        XCTAssertEqual(routes[1].directions, [0])
        XCTAssertNil(routes[2].agencyName)
        XCTAssertEqual(routes[2].directions, [], "a route with no stops")
        XCTAssertEqual(routes[2].operatorLabel, "Operator 5249")
    }

    func testStops() throws {
        let stops = try ServerJSON.decoder.decode([RouteStop].self, from: Fixture.data("stops"))
        XCTAssertEqual(stops.map(\.id), ["8220DB000002", "8250GA00286"])
        XCTAssertEqual(stops[1].seq, 2)
        XCTAssertEqual(stops[1].t, 95)
        XCTAssertEqual(stops[0].lat, 53.352241, accuracy: 1e-9)
    }

    func testError() throws {
        let error = try ServerJSON.decoder.decode(ServerError.self, from: Fixture.data("error"))
        XCTAssertFalse(error.error.isEmpty)
    }

    func testDatesWithAndWithoutFractionalSecondsOrOffsets() {
        XCTAssertEqual(ServerJSON.parseDate("2026-10-10T11:00:00Z"), elevenUTC)
        XCTAssertEqual(ServerJSON.parseDate("2026-10-10T12:00:00+01:00"), elevenUTC)
        let fractional = ServerJSON.parseDate("2026-10-10T11:00:00.250Z")
        XCTAssertEqual(fractional?.timeIntervalSince1970 ?? 0, elevenUTC.timeIntervalSince1970 + 0.25, accuracy: 0.001)
        XCTAssertNil(ServerJSON.parseDate("10 Oct 2026"))
    }

    func testNearby() throws {
        let response = try ServerJSON.decoder.decode(NearbyResponse.self, from: Fixture.data("nearby"))

        // Structure the app relies on.
        XCTAssertFalse(response.departures.isEmpty)
        XCTAssertFalse(response.stops.isEmpty)
        for departure in response.departures {
            XCTAssertNotNil(response.stop(withId: departure.stopId), "every row's stop is in stops: \(departure.stopId)")
            XCTAssertLessThanOrEqual(departure.times.count, 3)
            XCTAssertEqual(departure.times.map(\.at), departure.times.map(\.at).sorted(), "times ascend")
            XCTAssertFalse(departure.id.isEmpty)
            for time in departure.times where time.cancelled {
                XCTAssertNotEqual(time.source, .live, "a cancelled time is never live")
            }
        }
        XCTAssertTrue(response.departures.contains { $0.headsign == nil }, "the fixture has a row without a headsign")
        XCTAssertTrue(response.departures.contains { $0.headsign != nil })

        // Values from the server fixture.
        let first = try XCTUnwrap(response.departures.first)
        XCTAssertEqual(first.route, "39A")
        XCTAssertEqual(first.agencyId, "5249")
        XCTAssertEqual(first.direction, 0)
        XCTAssertEqual(first.headsign, "Ongar")
        XCTAssertEqual(first.stopId, "8220DB000400")
        XCTAssertEqual(first.distanceM, 90)
        let time = try XCTUnwrap(first.times.first)
        XCTAssertEqual(time.tripId, "5913_56733")
        XCTAssertEqual(time.delay, 120)
        XCTAssertEqual(time.source, .live)
        XCTAssertFalse(time.cancelled)
        XCTAssertEqual(ServerJSON.parseDate("2026-10-10T12:02:00+01:00"), time.at, "Europe/Dublin offset")
        XCTAssertEqual(time.at, ServerJSON.parseDate("2026-10-10T11:02:00Z"))
        let stop = try XCTUnwrap(response.stop(withId: "8220DB000400"))
        XCTAssertEqual(stop.name, "College Green")
        XCTAssertEqual(stop.lat, 53.3441, accuracy: 1e-9)
        XCTAssertEqual(stop.lon, -6.2595, accuracy: 1e-9)
        XCTAssertEqual(stop.distanceM, 90)
    }

    func testSearch() throws {
        let response = try ServerJSON.decoder.decode(SearchResponse.self, from: Fixture.data("search"))

        XCTAssertFalse(response.stops.isEmpty)
        XCTAssertFalse(response.routes.isEmpty)
        for stop in response.stops {
            XCTAssertFalse(stop.modes.isEmpty, "every stop has at least one known mode")
        }

        // Values from the server fixture.
        let stop = try XCTUnwrap(response.stops.first)
        XCTAssertEqual(stop.name, "Dún Laoghaire (Mallin)")
        XCTAssertEqual(stop.modes, [.train])
        let route = try XCTUnwrap(response.routes.first)
        XCTAssertEqual(route.name, "46A")
        XCTAssertEqual(route.agencyId, "5249")
        XCTAssertEqual(route.agencyName, "Dublin Bus")
        XCTAssertEqual(route.mode, .bus)
        XCTAssertEqual(route.headsign(for: 0), "Dún Laoghaire")
        XCTAssertEqual(route.headsign(for: 1), "Phoenix Park")
        // No agency_name: the operator falls back to the agency ID.
        XCTAssertNil(response.routes[1].agencyName)
        XCTAssertEqual(response.routes[1].operatorLabel, "Operator 5401")

        // Same-named stops come as one result, nearest first; a server not
        // given a point (or this one, for a stop alone) may leave stop_ids out.
        XCTAssertEqual(stop.stopIds, ["8350IR0032"])
        XCTAssertEqual(response.stops[1].stopIds, ["8220DB002039", "8220DB002040"])
        XCTAssertEqual(response.stops[2].stopIds, ["8220DB004321"])

        // The routes that go there, each from a stop near the searched point.
        let there = try XCTUnwrap(response.routesThere)
        XCTAssertEqual(there.count, 2)
        let dart = there[0]
        XCTAssertEqual(dart.ref, RouteRef(name: "DART", agencyId: "IR"))
        XCTAssertEqual(dart.operatorLabel, "Irish Rail")
        XCTAssertEqual(dart.mode, .train)
        XCTAssertEqual(dart.direction, 1)
        XCTAssertEqual(dart.headsign, "Bray (Daly)")
        XCTAssertEqual(dart.headsigns, ["Bray (Daly)", "Greystones"])
        XCTAssertEqual(dart.from, RouteThereResult.FromStop(id: "8220IR0132", name: "Tara Street", lat: 53.3471, lon: -6.2546, distanceMetres: 420))
        XCTAssertEqual(dart.to, RouteThereResult.ToStop(id: "8350IR0032", name: "Dún Laoghaire (Mallin)"))
        // No headsign: the row names the stop it goes to, and route focus
        // lists every time (nothing to narrow them by).
        let seven = there[1]
        XCTAssertNil(seven.headsign)
        XCTAssertEqual(seven.headsigns, [])
        XCTAssertEqual(seven.destination, "Dún Laoghaire")
        XCTAssertEqual(seven.operatorLabel, "Operator 5401")
        XCTAssertEqual(seven.from.distanceMetres, 90)
        XCTAssertEqual(there.map(\.from.distanceMetres), [420, 90], "the server's order is kept")
    }

    func testDepartures() throws {
        let response = try ServerJSON.decoder.decode(StopDepartures.self, from: Fixture.data("departures"))

        // Structure the app relies on.
        XCTAssertFalse(response.departures.isEmpty)
        XCTAssertFalse(response.stop.modes.isEmpty, "the stop lists the modes of its routes")
        // One board for several stops (stop_id=8220DB000400,8220DB000401): each
        // row says which it leaves from; the stop is the first one asked.
        XCTAssertEqual(Set(response.departures.map(\.stopId)), ["8220DB000400", "8220DB000401"])
        for departure in response.departures {
            XCTAssertEqual(departure.distanceM, 0)
            XCTAssertLessThanOrEqual(departure.times.count, 3)
            XCTAssertEqual(departure.times.map(\.at), departure.times.map(\.at).sorted(), "times ascend")
        }
        XCTAssertEqual(response.departures.map { $0.times.first?.at ?? .distantFuture },
                       response.departures.map { $0.times.first?.at ?? .distantFuture }.sorted(), "rows sort by first time")

        // Values from the server's fixture.
        XCTAssertEqual(response.stop.id, "8220DB000400")
        XCTAssertEqual(response.stop.name, "College Green")
        XCTAssertEqual(response.stop.code, "400")
        XCTAssertEqual(response.stop.lat, 53.3441, accuracy: 1e-9)
        XCTAssertEqual(response.stop.lon, -6.2595, accuracy: 1e-9)
        XCTAssertEqual(response.stop.modes, [.bus])
        let first = try XCTUnwrap(response.departures.first)
        XCTAssertEqual(first.route, "39A")
        XCTAssertEqual(first.direction, 0)
        XCTAssertEqual(first.headsign, "Ongar")
        let time = try XCTUnwrap(first.times.first)
        XCTAssertEqual(time.delay, 120)
        XCTAssertEqual(time.source, .live)
        XCTAssertFalse(time.cancelled)
        XCTAssertEqual(first.times.map(\.source), [.live, .realtime, .timetable])
        XCTAssertEqual(first.times.map(\.cancelled), [false, false, true])
        XCTAssertNil(response.departures[1].headsign)
        let other = try XCTUnwrap(response.departures.last)
        XCTAssertEqual(other.route, "16")
        XCTAssertEqual(other.headsign, "Dublin Airport")
        XCTAssertEqual(other.stopId, "8220DB000401")
    }

    func testStations() throws {
        let stations = try ServerJSON.decoder.decode([Station].self, from: Fixture.data("stations"))

        XCTAssertFalse(stations.isEmpty)
        XCTAssertEqual(Set(stations.map(\.id)).count, stations.count, "one entry per station")
        for station in stations {
            XCTAssertFalse(station.name.isEmpty)
            XCTAssertTrue((51.3...55.5).contains(station.lat) && (-10.8...(-5.3)).contains(station.lon), "in Ireland: \(station.name)")
        }

        // Values from the server's fixture.
        let dawson = try XCTUnwrap(stations.first { $0.name == "Dawson" })
        XCTAssertEqual(dawson.id, "8250GA00317")
        XCTAssertEqual(dawson.lat, 53.3402, accuracy: 1e-9)
        XCTAssertEqual(dawson.lon, -6.2588, accuracy: 1e-9)
    }

    func testRides() throws {
        let response = try ServerJSON.decoder.decode(RidesResponse.self, from: Fixture.data("rides"))

        XCTAssertEqual(response.from, RideStop(id: "8250DB002859", name: "Ballinteer Pk"))
        XCTAssertEqual(response.to, RideStop(id: "8250DB002825", name: "Dundrum Luas"))
        XCTAssertEqual(response.mode, .bus)
        XCTAssertTrue(response.served)
        XCTAssertNil(response.nextDeparture, "null while there are rides")

        // Structure the app relies on.
        XCTAssertEqual(response.rides.map(\.depart.at), response.rides.map(\.depart.at).sorted(), "by departure")
        for ride in response.rides {
            XCTAssertGreaterThanOrEqual(ride.arrive.at, ride.depart.at, "never arrives before it leaves: \(ride.tripId)")
            XCTAssertFalse(ride.cancelled && ride.untracked, "a cancelled ride is never untracked")
        }

        // Values from the server's fixture.
        XCTAssertEqual(response.rides.map(\.tripId), ["6088_3824", "6088_3825", "6088_3826"])
        let live = response.rides[0]
        XCTAssertEqual(live, Ride(
            tripId: "6088_3824", headsign: "Dundrum Luas",
            depart: Ride.Departure(at: elevenUTC.addingTimeInterval(4 * 60), delay: 489, source: .live),
            arrive: Ride.Arrival(at: elevenUTC.addingTimeInterval(9 * 60), source: .live, basis: .trip)
        ))
        XCTAssertFalse(live.arrive.isApproximate)
        let cancelled = response.rides[1]
        XCTAssertTrue(cancelled.cancelled)
        XCTAssertEqual(cancelled.depart.source, .realtime)
        XCTAssertEqual(cancelled.arrive.at, elevenUTC.addingTimeInterval(25 * 60))
        let untracked = response.rides[2]
        XCTAssertTrue(untracked.untracked)
        XCTAssertNil(untracked.headsign, "omitted when empty")
        XCTAssertEqual(untracked.depart.source, .timetable)
        XCTAssertEqual(untracked.arrive.basis, .runTime)
        XCTAssertTrue(untracked.arrive.isApproximate)
    }
}
