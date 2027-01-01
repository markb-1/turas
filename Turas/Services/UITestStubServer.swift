#if DEBUG
import Foundation
import MapKit

/// Canned answers for the UI smoke test (launched with TURAS_UITEST_STUB=1),
/// so it runs the same on CI without a server. Times are built from the
/// current date so rows look live. Between them, the bus timeline and the
/// College Green stop view show every time style: live and realtime (each
/// late and on time), timetable and cancelled. Searches for "dundrum" and
/// "malahide" have routes that go there, merged stops and places. Only the
/// paths the home screen uses are known; anything else is a 404.
enum UITestStubServer {
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func body(for url: URL) -> (status: Int, json: String) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        switch url.path {
        case "/api/v1/nearby":
            return (200, nearby(mode: value("mode") ?? "bus"))
        case "/api/v1/search":
            return (200, search(query: value("q") ?? "", located: value("lat") != nil && value("lon") != nil))
        case "/api/v1/stops":
            return (200, stops(route: value("route") ?? "", direction: value("direction") ?? "0"))
        case "/api/v1/vehicles":
            return (200, vehicles(mode: value("mode") ?? "bus"))
        case "/api/v1/arrivals", "/api/v1/luas/arrivals":
            return (200, arrivals(route: value("route") ?? "39A", direction: value("direction") ?? "0"))
        case "/api/v1/routes":
            return (200, "[]")
        case "/api/v1/stations":
            return stations(mode: value("mode") ?? "")
        case "/api/v1/departures":
            return departures(stopIds: (value("stop_id") ?? "").split(separator: ",").map(String.init))
        case "/api/v1/rides":
            if value("route") == "14", ridesFailures.takeOne() { return (503, #"{"error": "loading schedule"}"#) }
            return (200, rides(route: value("route") ?? "", from: value("from") ?? "", to: value("to") ?? ""))
        default:
            return (404, #"{"error": "not stubbed"}"#)
        }
    }

    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func at(_ minutes: Int) -> String {
        formatter.string(from: Date().addingTimeInterval(TimeInterval(minutes * 60)))
    }

    /// `delay` is in seconds; 120 or more on a live or realtime first time
    /// shows the late note.
    private static func time(_ minutes: Int, source: String = "live", delay: Int = 0, cancelled: Bool = false) -> String {
        #"{"trip_id": "stub-\#(minutes)", "at": "\#(at(minutes))", "delay": \#(delay), "source": "\#(source)", "cancelled": \#(cancelled)}"#
    }

    private static func nearby(mode: String) -> String {
        switch mode {
        case "luas":
            return """
            {"stops": [{"id": "LUAS-ABB", "name": "Abbey Street", "lat": 53.3486, "lon": -6.2584, "distance_m": 510}],
             "departures": [{"route": "Red", "agency_id": "10000", "direction": 0, "headsign": "Tallaght", "stop_id": "LUAS-ABB", "distance_m": 510,
                             "times": [\(time(3)), \(time(9)), \(time(15))]}]}
            """
        case "train":
            return """
            {"stops": [{"id": "IR-TARA", "name": "Tara Street", "lat": 53.3470, "lon": -6.2545, "distance_m": 350}],
             "departures": [{"route": "DART", "agency_id": "IR", "direction": 1, "headsign": "Bray", "stop_id": "IR-TARA", "distance_m": 350,
                             "times": [\(time(6)), \(time(21, source: "timetable"))]}]}
            """
        default:
            return """
            {"stops": [{"id": "8220DB000400", "name": "College Green", "lat": 53.3441, "lon": -6.2595, "distance_m": 90},
                       {"id": "8220DB000404", "name": "Trinity", "lat": 53.3447, "lon": -6.2580, "distance_m": 120},
                       {"id": "8220DB000401", "name": "Dame Street", "lat": 53.3439, "lon": -6.2630, "distance_m": 230}],
             "departures": [
               {"route": "39A", "agency_id": "1", "direction": 0, "headsign": "Ongar", "stop_id": "8220DB000400", "distance_m": 90,
                "times": [\(time(2, delay: 180)), \(time(14, source: "realtime")), \(time(27, source: "timetable"))]},
               {"route": "15", "agency_id": "1", "direction": 0, "headsign": "Clongriffin", "stop_id": "8220DB000400", "distance_m": 90,
                "times": [\(time(4, source: "realtime")), \(time(16, source: "realtime")), \(time(31, source: "timetable"))]},
               {"route": "16", "agency_id": "1", "direction": 1, "headsign": "Ballinteer", "stop_id": "8220DB000401", "distance_m": 230,
                "times": [\(time(5, source: "realtime", cancelled: true)), \(time(19, cancelled: true))]},
               {"route": "46A", "agency_id": "1", "direction": 0, "stop_id": "8220DB000400", "distance_m": 90,
                "times": [\(time(8, source: "timetable"))]}
             ]}
            """
        }
    }

    /// "col": College Green; "39": the 39A; "dundrum" and "malahide": the
    /// routes that go there, their stops and the routes ending there. As the
    /// server, the routes there and merged stops (`stop_ids`) come only for a
    /// search sent with a point; without one, same-named stops are listed
    /// one by one.
    private static func search(query: String, located: Bool) -> String {
        let folded = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if folded.hasPrefix("dund") {
            return dundrum(located: located)
        }
        if folded.hasPrefix("mal") {
            return malahide(located: located)
        }
        let stops = folded.hasPrefix("col")
            ? #"[{"id": "8220DB000400", "name": "College Green", "lat": 53.3441, "lon": -6.2595, "modes": ["bus"]}]"#
            : "[]"
        let routes = folded.hasPrefix("39")
            ? #"[{"name": "39A", "agency_id": "1", "agency_name": "Dublin Bus", "mode": "bus", "headsign_outbound": "Ongar", "headsign_inbound": "UCD Belfield"}]"#
            : "[]"
        return #"{"stops": \#(stops), "routes": \#(routes)}"#
    }

    private static func routeThere(_ name: String, agency: String, agencyName: String?, mode: String, direction: Int,
                                   headsigns: [String], from: (id: String, name: String, lat: Double, lon: Double, metres: Int),
                                   to: (id: String, name: String)) -> String {
        let agencyField = agencyName.map { #""agency_name": "\#($0)", "# } ?? ""
        let list = headsigns.map { "\"\($0)\"" }.joined(separator: ", ")
        return """
        {"name": "\(name)", "agency_id": "\(agency)", \(agencyField)"mode": "\(mode)", "direction": \(direction), "headsign": "\(headsigns[0])",
         "headsigns": [\(list)],
         "from": {"id": "\(from.id)", "name": "\(from.name)", "lat": \(from.lat), "lon": \(from.lon), "distance_m": \(from.metres)},
         "to": {"id": "\(to.id)", "name": "\(to.name)"}}
        """
    }

    /// One stop result: merged (with `stop_ids`) when located, else one per member.
    private static func stopResults(_ name: String, mode: String, members: [(id: String, lat: Double, lon: Double)], located: Bool) -> [String] {
        if located {
            let ids = members.map { "\"\($0.id)\"" }.joined(separator: ", ")
            let first = members[0]
            return [#"{"id": "\#(first.id)", "name": "\#(name)", "lat": \#(first.lat), "lon": \#(first.lon), "modes": ["\#(mode)"], "stop_ids": [\#(ids)]}"#]
        }
        return members.map { #"{"id": "\#($0.id)", "name": "\#(name)", "lat": \#($0.lat), "lon": \#($0.lon), "modes": ["\#(mode)"]}"# }
    }

    /// The four "Dundrum Luas" bus stops, nearest College Green first.
    static let dundrumLuasMembers: [(id: String, lat: Double, lon: Double)] = [
        ("8250DB006041", 53.2923, -6.2448), ("8250DB002825", 53.2927, -6.2441),
        ("8250DB007981", 53.2919, -6.2455), ("8250DB002866", 53.2930, -6.2452),
    ]

    /// The server's answer from College Green on the 2026-12-14 feed (IDs,
    /// names, order and distances; places approximate). The other "Dundrum"
    /// bus stops are in Tipperary.
    private static func dundrum(located: Bool) -> String {
        let routesThere = located ? """
        , "routes_there": [
          \(routeThere("Green", agency: "10000", agencyName: "LUAS", mode: "luas", direction: 0, headsigns: ["Brides Glen", "Sandyford"],
                       from: ("8220GA00035", "Trinity", 53.3454, -6.2586, 155), to: ("8250GA00287", "Dundrum"))),
          \(routeThere("14", agency: "1", agencyName: "Dublin Bus", mode: "bus", direction: 0, headsigns: ["Dundrum Luas"],
                       from: ("8220DB007581", "College Green", 53.3448, -6.2628, 255), to: ("8250DB002864", "Dundrum Castle"))),
          \(routeThere("44", agency: "1", agencyName: "Dublin Bus", mode: "bus", direction: 0, headsigns: ["Enniskerry"],
                       from: ("8220DB000340", "Townsend Street", 53.3459, -6.2551, 311), to: ("8250DB002820", "Dundrum Business Pk"))),
          \(routeThere("44D", agency: "1", agencyName: "Dublin Bus", mode: "bus", direction: 0, headsigns: ["Dundrum Luas"],
                       from: ("8220DB000340", "Townsend Street", 53.3459, -6.2551, 311), to: ("8250DB002820", "Dundrum Business Pk"))),
          \(routeThere("74", agency: "1", agencyName: "Dublin Bus", mode: "bus", direction: 0, headsigns: ["Dundrum"],
                       from: ("8220DB007889", "Burgh Quay", 53.3470, -6.2570, 343), to: ("8250DB002841", "Dundrum Centre")))]
        """ : ""
        var stops = stopResults("Dundrum", mode: "luas", members: [("8250GA00287", 53.2924, -6.2451), ("8250GA00286", 53.2926, -6.2449)], located: located)
            + stopResults("Dundrum", mode: "bus", members: [("8430B3348601", 52.5537, -7.9783), ("8430B335161", 52.5540, -7.9790)], located: located)
            + stopResults("Dundrum Luas", mode: "bus", members: dundrumLuasMembers, located: located)
            + stopResults("Dundrum TC N", mode: "bus", members: [("8250DB007718", 53.2885, -6.2420), ("8250DB004486", 53.2887, -6.2418)], located: located)
            + stopResults("Dundrum North", mode: "bus", members: [("8250DB007715", 53.2905, -6.2445)], located: located)
            + stopResults("Dundrum South", mode: "bus", members: [("8250DB007717", 53.2860, -6.2440)], located: located)
            + stopResults("Dundrum Castle", mode: "bus", members: [("8250DB002842", 53.2874, -6.2463), ("8250DB002864", 53.2872, -6.2466)], located: located)
            + stopResults("Dundrum Centre", mode: "bus", members: [("8250DB002841", 53.2872, -6.2401)], located: located)
        stops = Array(stops.prefix(8))
        return """
        {"stops": [\(stops.joined(separator: ",\n"))],
         "routes": [{"name": "14", "agency_id": "1", "agency_name": "Dublin Bus", "mode": "bus", "headsign_outbound": "Dundrum Luas", "headsign_inbound": "Beaumont"},
                    {"name": "44B", "agency_id": "1", "agency_name": "Dublin Bus", "mode": "bus", "headsign_outbound": "Glencullen", "headsign_inbound": "Dundrum Luas"},
                    {"name": "74", "agency_id": "1", "agency_name": "Dublin Bus", "mode": "bus", "headsign_outbound": "Dundrum", "headsign_inbound": "Eden Quay"}]\(routesThere)}
        """
    }

    private static func malahide(located: Bool) -> String {
        let routesThere = located ? """
        , "routes_there": [
          \(routeThere("142", agency: "1", agencyName: "Dublin Bus", mode: "bus", direction: 1, headsigns: ["Coast Road"],
                       from: ("8220DB007582", "College Green", 53.3447, -6.2570, 183), to: ("8240DB003585", "Malahide Stn"))),
          \(routeThere("32X", agency: "1", agencyName: "Dublin Bus", mode: "bus", direction: 1, headsigns: ["Malahide"],
                       from: ("8220DB007585", "National Gallery", 53.3410, -6.2530, 461), to: ("8240DB003621", "Malahide Beach"))),
          \(routeThere("DART", agency: "IR", agencyName: "Irish Rail", mode: "train", direction: 0, headsigns: ["Malahide"],
                       from: ("8220IR0025", "Tara Street", 53.3471, -6.2546, 490), to: ("8240IR0020", "Malahide"))),
          \(routeThere("rail", agency: "IR", agencyName: "Irish Rail", mode: "train", direction: 1, headsigns: ["Dundalk (Clarke)", "Drogheda (MacBride)"],
                       from: ("8220IR0025", "Tara Street", 53.3471, -6.2546, 490), to: ("8240IR0020", "Malahide"))),
          \(routeThere("rail", agency: "IR", agencyName: "Irish Rail", mode: "train", direction: 0, headsigns: ["Dundalk (Clarke)", "Drogheda (MacBride)"],
                       from: ("8220IR0025", "Tara Street", 53.3471, -6.2546, 490), to: ("8240IR0020", "Malahide"))),
          \(routeThere("H2", agency: "1", agencyName: "Dublin Bus", mode: "bus", direction: 0, headsigns: ["Malahide"],
                       from: ("8220DB007591", "Abbey St Lower", 53.3487, -6.2553, 561), to: ("8240DB003621", "Malahide Beach"))),
          \(routeThere("42", agency: "1", agencyName: "Dublin Bus", mode: "bus", direction: 0, headsigns: ["Portmarnock"],
                       from: ("8220DB001184", "Talbot St East", 53.3510, -6.2500, 840), to: ("8240DB003640", "Malahide Demesne")))]
        """ : ""
        var stops = stopResults("Malahide", mode: "train", members: [("8240IR0020", 53.4507, -6.1563)], located: located)
            + stopResults("Malahide Stn", mode: "bus", members: [("8240DB003634", 53.4505, -6.1552), ("8240DB003585", 53.4506, -6.1550)], located: located)
            + stopResults("Malahide Golf", mode: "bus", members: [("8240DB006053", 53.4400, -6.1740)], located: located)
            + stopResults("Malahide Road", mode: "bus", members: [("8220DB000965", 53.3640, -6.2350)], located: located)
            + stopResults("Malahide Beach", mode: "bus", members: [("8240DB003621", 53.4483, -6.1363), ("8240DB003590", 53.4485, -6.1365)], located: located)
            + stopResults("Malahide Demesne", mode: "bus", members: [("8240DB003639", 53.4461, -6.1745), ("8240DB003640", 53.4463, -6.1741)], located: located)
            + stopResults("Malahide Rd Rnbt", mode: "bus", members: [("8240DB006054", 53.4300, -6.1900)], located: located)
            + stopResults("Malahide Village", mode: "bus", members: [("8240DB004387", 53.4500, -6.1540), ("8240DB003586", 53.4502, -6.1543)], located: located)
        stops = Array(stops.prefix(8))
        return """
        {"stops": [\(stops.joined(separator: ",\n"))],
         "routes": [{"name": "H2", "agency_id": "1", "agency_name": "Dublin Bus", "mode": "bus", "headsign_outbound": "Malahide", "headsign_inbound": "Abbey St Lower"},
                    {"name": "32X", "agency_id": "1", "agency_name": "Dublin Bus", "mode": "bus", "headsign_outbound": "UCD Belfield", "headsign_inbound": "Malahide"}]\(routesThere)}
        """
    }

    /// One route stop: `(id, name, lat, lon)` at `seq`, 90 s apart.
    private static func routeStops(_ stops: [(String, String, Double, Double)]) -> String {
        "[" + stops.enumerated().map { index, stop in
            #"{"id": "\#(stop.0)", "name": "\#(stop.1)", "lat": \#(stop.2), "lon": \#(stop.3), "seq": \#(index + 1), "t": \#(index * 90)}"#
        }.joined(separator: ",\n") + "]"
    }

    private static func stops(route: String, direction: String) -> String {
        switch (route, direction) {
        case ("14", "0"):
            return routeStops([("8220DB007581", "College Green", 53.3448, -6.2628), ("8220DB001358", "S Great George's St", 53.3428, -6.2645),
                               ("8220DB001360", "Redmond's Hill", 53.3355, -6.2655), ("8220DB001071", "Rathmines", 53.3226, -6.2654),
                               ("8250DB002842", "Dundrum Castle", 53.2874, -6.2463), ("8250DB006041", "Dundrum Luas", 53.2923, -6.2448)])
        case ("15", "0"):
            return routeStops([("8220DB000400", "College Green", 53.3441, -6.2595), ("8220DB000273", "Lr Abbey St", 53.3489, -6.2546),
                               ("8220DB000519", "Clontarf Rd", 53.3637, -6.2235), ("8220DB001740", "Clongriffin", 53.4030, -6.1520)])
        case ("44", "0"):
            return routeStops([("8220DB000340", "Townsend Street", 53.3459, -6.2551), ("8220DB000495", "Clare Street", 53.3412, -6.2500),
                               ("8250DB002820", "Dundrum Business Pk", 53.3033, -6.2452), ("8250DB004105", "Enniskerry Village", 53.1930, -6.1700)])
        case ("Green", "0"):
            return routeStops([("8220GA00035", "Trinity", 53.3454, -6.2586), ("8220GA00281", "Dawson", 53.3402, -6.2588),
                               ("8220GA00282", "St. Stephen's Green", 53.3391, -6.2612), ("8220GA00283", "Harcourt", 53.3335, -6.2629),
                               ("8250GA00284", "Ranelagh", 53.3262, -6.2562), ("8250GA00285", "Milltown", 53.3105, -6.2516),
                               ("8250GA00287", "Dundrum", 53.2924, -6.2451), ("8250GA00292", "Sandyford", 53.2775, -6.2047),
                               ("8250GA00299", "Brides Glen", 53.2421, -6.1428)])
        case ("DART", "0"):
            return routeStops([("8220IR0025", "Tara Street", 53.3471, -6.2546), ("8220IR0007", "Connolly", 53.3531, -6.2489),
                               ("8220IR0010", "Clontarf Road", 53.3626, -6.2275), ("8240IR0012", "Howth Junction", 53.3907, -6.1543),
                               ("8240IR0017", "Portmarnock", 53.4170, -6.1514), ("8240IR0020", "Malahide", 53.4507, -6.1563)])
        default:
            break
        }
        guard route == "39A" else { return "[]" }
        if direction == "1" {
            return """
            [{"id": "8220DB000402", "name": "Dame Street (inbound)", "lat": 53.3441, "lon": -6.2658, "seq": 1, "t": 0},
             {"id": "8220DB000403", "name": "College Green (inbound)", "lat": 53.3443, "lon": -6.2593, "seq": 2, "t": 90}]
            """
        }
        return """
        [{"id": "8220DB000400", "name": "College Green", "lat": 53.3441, "lon": -6.2595, "seq": 1, "t": 0},
         {"id": "8220DB000401", "name": "Dame Street", "lat": 53.3439, "lon": -6.2630, "seq": 2, "t": 90},
         {"id": "8220DB000405", "name": "Christchurch", "lat": 53.3434, "lon": -6.2710, "seq": 3, "t": 180}]
        """
    }

    private static func vehicles(mode: String) -> String {
        guard mode == "bus" else { return "[]" }
        return """
        [{"id": "V1", "trip_id": "stub-2", "route": "39A", "agency_id": "1", "headsign": "Ongar", "direction": 0,
          "lat": 53.3438, "lon": -6.2630, "bearing": 260, "timestamp": "\(at(0))", "mode": "bus"},
         {"id": "V14", "trip_id": "stub-14a", "route": "14", "agency_id": "1", "headsign": "Dundrum Luas", "direction": 0,
          "lat": 53.2745, "lon": -6.2580, "bearing": 40, "timestamp": "\(at(0))", "mode": "bus"}]
        """
    }

    /// Where each stub route's trips go. The Green Line's include a short run
    /// (St. Stephen's Green) that stops short of Dundrum, and the DART's a
    /// Howth train: a route there must not offer them.
    private static func arrivals(route: String, direction: String) -> String {
        let leaving: [(minutes: Int, headsign: String, source: String)]
        switch (route, direction) {
        case ("14", "0"): leaving = [(4, "Dundrum Luas", "live"), (16, "Dundrum Luas", "realtime"), (31, "Dundrum Luas", "timetable")]
        case ("44", "0"): leaving = [(7, "Enniskerry", "realtime"), (37, "Enniskerry", "timetable")]
        case ("Green", "0"): leaving = [(2, "St. Stephen's Green", "live"), (3, "Brides Glen", "live"), (8, "Sandyford", "live"), (13, "Brides Glen", "live")]
        case ("DART", "0"): leaving = [(5, "Howth", "realtime"), (9, "Malahide", "live"), (24, "Malahide", "timetable")]
        default: return ongarArrivals(route: route)
        }
        return "[" + leaving.map { trip in
            #"{"trip_id": "stub-\#(route)-\#(trip.minutes)", "route": "\#(route)", "headsign": "\#(trip.headsign)", "delay": 0, "predicted_arrival": "\#(at(trip.minutes))", "is_live": \#(trip.source == "live"), "is_cancelled": false, "source": "\#(trip.source)"}"#
        }.joined(separator: ",\n") + "]"
    }

    // MARK: - Journeys

    /// How many more of the 14's `/rides` fail (`TURAS_UITEST_FAIL_RIDES`),
    /// for the card of a leg that has never answered.
    private static let ridesFailures = Countdown(Int(ProcessInfo.processInfo.environment["TURAS_UITEST_FAIL_RIDES"] ?? "") ?? 0)

    private final class Countdown: @unchecked Sendable {
        private let lock = NSLock()
        private var left: Int
        init(_ count: Int) { left = count }
        func takeOne() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard left > 0 else { return false }
            left -= 1
            return true
        }
    }

    /// The saved journey a stub run starts with when `TURAS_UITEST_JOURNEYS=1`:
    /// the 14 to Dundrum Luas then the Green, or the 116 to Balally Drive
    /// then the Green, to St. Stephen's Green.
    static let journey: Journey = {
        let ballinteer = SavedPlace(id: "8250DB002859", name: "Ballinteer Pk", lat: 53.2771, lon: -6.2541)
        let stephensGreen = SavedPlace(id: "8220GA00282", name: "St. Stephen's Green", lat: 53.3391, lon: -6.2612)
        let green = RouteRef(name: "Green", agencyId: "10000")
        let viaDundrum = Journey.Way(id: "A", legs: [
            Journey.Leg(route: RouteRef(name: "14", agencyId: "1"), mode: .bus, direction: 0, destinations: ["Dundrum Luas"],
                        from: ballinteer, to: SavedPlace(id: "8250DB002825", name: "Dundrum Luas", lat: 53.2927, lon: -6.2441)),
            Journey.Leg(route: green, mode: .luas, direction: 1, destinations: [],
                        from: SavedPlace(id: "8250GA00286", name: "Dundrum", lat: 53.2924, lon: -6.2451), to: stephensGreen),
        ], walks: [120], walkToStart: 180)
        let viaBalally = Journey.Way(id: "B", legs: [
            Journey.Leg(route: RouteRef(name: "116", agencyId: "1"), mode: .bus, direction: 1, destinations: ["Parnell Sq"],
                        from: ballinteer, to: SavedPlace(id: "8250DB004950", name: "Balally Drive", lat: 53.2853, lon: -6.2403)),
            Journey.Leg(route: green, mode: .luas, direction: 1, destinations: [],
                        from: SavedPlace(id: "8250GA00288", name: "Balally", lat: 53.2861, lon: -6.2367), to: stephensGreen),
        ], walks: [240], walkToStart: 180)
        return Journey(id: "stub-journey", name: "To St. Stephen's Green", ways: [viaDundrum, viaBalally])
    }()

    /// One `/rides` ride: minutes from now, live/realtime/timetable, a
    /// tram's run time (`basis: run_time`), untracked.
    private static func ride(_ trip: String, depart: Int, arrive: Int, source: String = "live", delay: Int = 0,
                             tram: Bool = false, untracked: Bool = false, headsign: String? = nil) -> String {
        let arriveSource = tram && source == "live" ? "timetable" : source
        let basis = tram && source == "live" ? "run_time" : "trip"
        let head = headsign.map { #""headsign": "\#($0)", "# } ?? ""
        return """
        {"trip_id": "stub-\(trip)", \(head)"cancelled": false, "untracked": \(untracked),
         "depart": {"at": "\(at(depart))", "delay": \(delay), "source": "\(source)"},
         "arrive": {"at": "\(at(arrive))", "source": "\(arriveSource)", "basis": "\(basis)"}}
        """
    }

    /// Way A: the 14 at +6 (live, 8 min late) makes the +19 tram with time to
    /// spare and misses the +10; the 14 at +21 (realtime) has 4 min for the
    /// +33, tight (else +51); the 14 at +36 has no bus reporting. Way B: the
    /// 116 at +16 has 6 min for the +34 tram at Balally, tight (realtime
    /// wants 7), missing the +27. Any other leg: three rides 8 min long.
    private static func rides(route: String, from: String, to: String) -> String {
        let list: [String]
        let mode: String
        switch (route, from) {
        case ("14", "8250DB002859"):
            mode = "bus"
            list = [ride("14a", depart: 6, arrive: 11, delay: 489, headsign: "Dundrum Luas"),
                    ride("14b", depart: 21, arrive: 27, source: "realtime", headsign: "Dundrum Luas"),
                    ride("14c", depart: 36, arrive: 42, source: "timetable", untracked: true, headsign: "Dundrum Luas")]
        case ("Green", "8250GA00286"):
            mode = "luas"
            list = [10, 19, 26, 33].map { ride("G\($0)", depart: $0, arrive: $0 + 15, tram: true, headsign: "Broombridge") }
                + [51, 58].map { ride("G\($0)", depart: $0, arrive: $0 + 15, source: "timetable", tram: true, headsign: "Parnell") }
        case ("116", "8250DB002859"):
            mode = "bus"
            list = [ride("116", depart: 16, arrive: 24, source: "realtime", headsign: "Parnell Sq")]
        case ("Green", "8250GA00288"):
            mode = "luas"
            list = [13, 20, 27, 34].map { ride("B\($0)", depart: $0, arrive: $0 + 17, tram: true, headsign: "Broombridge") }
                + [48, 55].map { ride("B\($0)", depart: $0, arrive: $0 + 17, source: "timetable", tram: true, headsign: "Parnell") }
        default:
            mode = "bus"
            list = [ride("\(route)-a", depart: 4, arrive: 12), ride("\(route)-b", depart: 14, arrive: 22, source: "realtime"),
                    ride("\(route)-c", depart: 24, arrive: 32, source: "timetable")]
        }
        return """
        {"from": {"id": "\(from)", "name": "\(from)"}, "to": {"id": "\(to)", "name": "\(to)"}, "mode": "\(mode)", "served": true,
         "rides": [\(list.joined(separator: ",\n"))], "next_departure": null}
        """
    }

    private static func ongarArrivals(route: String) -> String {
        """
        [{"trip_id": "stub-2", "route": "\(route)", "headsign": "Ongar", "delay": 180, "predicted_arrival": "\(at(2))", "is_live": true, "is_cancelled": false, "source": "live"},
         {"trip_id": "stub-14", "route": "\(route)", "headsign": "Ongar", "delay": 0, "predicted_arrival": "\(at(14))", "is_live": false, "is_cancelled": false, "source": "realtime"},
         {"trip_id": "stub-20", "route": "\(route)", "headsign": "Ongar", "delay": 0, "predicted_arrival": "\(at(20))", "is_live": false, "is_cancelled": false, "source": "timetable"},
         {"trip_id": "stub-27", "route": "\(route)", "headsign": "Ongar", "delay": 0, "predicted_arrival": "\(at(27))", "is_live": false, "is_cancelled": true, "source": "realtime"}]
        """
    }

    /// Every station of a mode, where they really are: within the Luas
    /// tab's 800 m of College Green, clear of the user's dot.
    private static func stations(mode: String) -> (status: Int, json: String) {
        switch mode {
        case "luas":
            return (200, """
            [{"id": "LUAS-ABB", "name": "Abbey Street", "lat": 53.3486, "lon": -6.2584},
             {"id": "LUAS-JER", "name": "Jervis", "lat": 53.3478, "lon": -6.2660}]
            """)
        case "train":
            return (200, """
            [{"id": "IR-CON", "name": "Connolly", "lat": 53.3531, "lon": -6.2489},
             {"id": "IR-TARA", "name": "Tara Street", "lat": 53.3470, "lon": -6.2545}]
            """)
        default:
            return (400, #"{"error": "mode must be luas or train"}"#)
        }
    }

    private static func stop(_ id: String, _ name: String, code: String?, lat: Double, lon: Double, mode: String) -> String {
        let codeField = code.map { #""code": "\#($0)", "# } ?? ""
        return #"{"id": "\#(id)", "name": "\#(name)", \#(codeField)"lat": \#(lat), "lon": \#(lon), "modes": ["\#(mode)"]}"#
    }

    /// One board for the stops asked for, as the server: the rows of every
    /// known one (each says which it leaves from), the first known one
    /// described, unknown ones skipped, and 404 when none is known. Only the
    /// four Dundrum Luas bus stops and the Dundrum Luas platforms are groups;
    /// any other list is its first stop.
    private static func departures(stopIds: [String]) -> (status: Int, json: String) {
        let platforms = ["8250GA00287", "8250GA00286"]
        if let first = stopIds.first(where: platforms.contains) {
            // A Luas board is both platforms whichever is asked.
            return (200, """
            {"stop": \(stop(first, "Dundrum", code: nil, lat: 53.2924, lon: -6.2451, mode: "luas")),
             "departures": [
               {"route": "Green", "agency_id": "10000", "direction": 0, "headsign": "Brides Glen", "stop_id": "\(first)", "distance_m": 0,
                "times": [\(time(2)), \(time(9)), \(time(16))]},
               {"route": "Green", "agency_id": "10000", "direction": 1, "headsign": "Broombridge", "stop_id": "\(first)", "distance_m": 0,
                "times": [\(time(4)), \(time(12))]}
             ]}
            """)
        }
        let members = dundrumLuasMembers.map(\.id)
        let asked = stopIds.filter(members.contains)
        guard let first = asked.first else { return departures(stopId: stopIds.first ?? "") }
        let rows: [(stop: String, json: String)] = [
            ("8250DB006041", #"{"route": "14", "agency_id": "1", "direction": 1, "headsign": "Beaumont", "stop_id": "8250DB006041", "distance_m": 0, "times": [\#(time(5)), \#(time(17, source: "realtime"))]}"#),
            ("8250DB002825", #"{"route": "44", "agency_id": "1", "direction": 0, "headsign": "Enniskerry", "stop_id": "8250DB002825", "distance_m": 0, "times": [\#(time(9, source: "realtime", delay: 240)), \#(time(39, source: "timetable"))]}"#),
            ("8250DB007981", #"{"route": "44", "agency_id": "1", "direction": 1, "headsign": "DCU", "stop_id": "8250DB007981", "distance_m": 0, "times": [\#(time(12, source: "timetable"))]}"#),
            ("8250DB002866", #"{"route": "75", "agency_id": "1", "direction": 0, "headsign": "Dun Laoghaire", "stop_id": "8250DB002866", "distance_m": 0, "times": [\#(time(3, source: "realtime")), \#(time(23, source: "timetable"))]}"#),
        ]
        let place = dundrumLuasMembers.first { $0.id == first }!
        let shown = rows.filter { asked.contains($0.stop) }.map(\.json)
        return (200, """
        {"stop": \(stop(first, "Dundrum Luas", code: String(first.suffix(4)), lat: place.lat, lon: place.lon, mode: "bus")),
         "departures": [\(shown.joined(separator: ",\n"))]}
        """)
    }

    /// Every route and direction at a stub stop, distance 0; 404 otherwise.
    private static func departures(stopId: String) -> (status: Int, json: String) {
        switch stopId {
        case "8220DB000400":
            return (200, """
            {"stop": \(stop("8220DB000400", "College Green", code: "400", lat: 53.3441, lon: -6.2595, mode: "bus")),
             "departures": [
               {"route": "39A", "agency_id": "1", "direction": 0, "headsign": "Ongar", "stop_id": "8220DB000400", "distance_m": 0,
                "times": [\(time(2, delay: 180)), \(time(14, source: "realtime")), \(time(27, source: "timetable", cancelled: true))]},
               {"route": "15", "agency_id": "1", "direction": 0, "headsign": "Clongriffin", "stop_id": "8220DB000400", "distance_m": 0,
                "times": [\(time(6, source: "realtime", delay: 300)), \(time(18, source: "realtime"))]},
               {"route": "46A", "agency_id": "1", "direction": 0, "headsign": "Dún Laoghaire", "stop_id": "8220DB000400", "distance_m": 0,
                "times": [\(time(8, source: "timetable"))]}
             ]}
            """)
        case "8220DB000401":
            return (200, """
            {"stop": \(stop("8220DB000401", "Dame Street", code: "401", lat: 53.3439, lon: -6.2630, mode: "bus")),
             "departures": [
               {"route": "16", "agency_id": "1", "direction": 1, "headsign": "Ballinteer", "stop_id": "8220DB000401", "distance_m": 0,
                "times": [\(time(5, source: "realtime", cancelled: true)), \(time(19, cancelled: true))]}
             ]}
            """)
        case "8220DB000404":
            return (200, """
            {"stop": \(stop("8220DB000404", "Trinity", code: "404", lat: 53.3447, lon: -6.2580, mode: "bus")), "departures": []}
            """)
        case "LUAS-ABB":
            return (200, """
            {"stop": \(stop("LUAS-ABB", "Abbey Street", code: nil, lat: 53.3486, lon: -6.2584, mode: "luas")),
             "departures": [
               {"route": "Red", "agency_id": "10000", "direction": 0, "headsign": "Tallaght", "stop_id": "LUAS-ABB", "distance_m": 0,
                "times": [\(time(3)), \(time(9)), \(time(15))]},
               {"route": "Red", "agency_id": "10000", "direction": 1, "headsign": "The Point", "stop_id": "LUAS-ABB", "distance_m": 0,
                "times": [\(time(4)), \(time(11))]}
             ]}
            """)
        case "LUAS-JER":
            return (200, """
            {"stop": \(stop("LUAS-JER", "Jervis", code: nil, lat: 53.3478, lon: -6.2660, mode: "luas")),
             "departures": [
               {"route": "Red", "agency_id": "10000", "direction": 0, "headsign": "Tallaght", "stop_id": "LUAS-JER", "distance_m": 0,
                "times": [\(time(5)), \(time(11))]}
             ]}
            """)
        case "IR-TARA":
            return (200, """
            {"stop": \(stop("IR-TARA", "Tara Street", code: nil, lat: 53.3470, lon: -6.2545, mode: "train")),
             "departures": [
               {"route": "DART", "agency_id": "IR", "direction": 1, "headsign": "Bray", "stop_id": "IR-TARA", "distance_m": 0,
                "times": [\(time(6)), \(time(21, source: "timetable"))]},
               {"route": "DART", "agency_id": "IR", "direction": 0, "headsign": "Howth", "stop_id": "IR-TARA", "distance_m": 0,
                "times": [\(time(9))]}
             ]}
            """)
        case "IR-CON":
            return (200, """
            {"stop": \(stop("IR-CON", "Connolly", code: nil, lat: 53.3531, lon: -6.2489, mode: "train")),
             "departures": [
               {"route": "DART", "agency_id": "IR", "direction": 1, "headsign": "Greystones", "stop_id": "IR-CON", "distance_m": 0,
                "times": [\(time(7))]}
             ]}
            """)
        default:
            return (404, #"{"error": "unknown stop"}"#)
        }
    }

    final class StubProtocol: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let (status, json) = UITestStubServer.body(for: url)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }
}

/// One canned place, so the smoke test's place search is hermetic.
struct UITestStubPlaceSearch: PlaceSearching {
    func searchPlaces(_ query: String) async throws -> [PlaceResult] {
        let query = query.lowercased()
        if query.hasPrefix("pho") {
            return [PlaceResult(id: "phoenix", name: "Phoenix Park", subtitle: "Dublin 8", lat: 53.3559, lon: -6.3298)]
        }
        if query.hasPrefix("dund") {
            return [PlaceResult(id: "dundrum-tc", name: "Dundrum Town Centre", subtitle: "Sandyford Road, Dublin 16", lat: 53.2867, lon: -6.2421),
                    PlaceResult(id: "dundrum", name: "Dundrum", subtitle: "Dublin 14", lat: 53.2920, lon: -6.2460)]
        }
        if query.hasPrefix("mal") {
            return [PlaceResult(id: "malahide-castle", name: "Malahide Castle", subtitle: "Malahide, County Dublin", lat: 53.4437, lon: -6.1663)]
        }
        return []
    }
}
#endif
