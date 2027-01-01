import Foundation

/// One leg of a saved journey: a route and direction from one stop to a
/// later one, with every trip in the next 150 minutes timed at both ends
/// (GET /api/v1/rides).
///
/// `served` is false when no trip of the route calls at `from` and later
/// at `to` in that direction (the feed changed): `rides` is then empty and
/// the way needs editing. `nextDeparture` is set only when `rides` is empty
/// and the leg is served: the next timetabled departure within 7 days.
struct RidesResponse: Decodable, Equatable, Sendable {
    let from: RideStop
    let to: RideStop
    let mode: TransportMode
    let served: Bool
    let rides: [Ride]
    let nextDeparture: Date?

    init(from: RideStop, to: RideStop, mode: TransportMode, served: Bool = true, rides: [Ride], nextDeparture: Date? = nil) {
        self.from = from
        self.to = to
        self.mode = mode
        self.served = served
        self.rides = rides
        self.nextDeparture = nextDeparture
    }

    /// A null or missing `rides` decodes as empty, and a missing `served`
    /// as true, so a newer server never blanks a journey.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        from = try container.decode(RideStop.self, forKey: .from)
        to = try container.decode(RideStop.self, forKey: .to)
        mode = try container.decode(TransportMode.self, forKey: .mode)
        served = try container.decodeIfPresent(Bool.self, forKey: .served) ?? true
        rides = try container.decodeIfPresent([Ride].self, forKey: .rides) ?? []
        nextDeparture = try container.decodeIfPresent(NextDeparture.self, forKey: .nextDeparture)?.at
    }

    private struct NextDeparture: Decodable {
        let at: Date
    }

    private enum CodingKeys: String, CodingKey {
        case from, to, mode, served, rides
        case nextDeparture = "next_departure"
    }
}

/// An end of a ride.
struct RideStop: Decodable, Hashable, Sendable {
    let id: String
    let name: String
}

/// One trip from the boarding stop to the stop it is left at.
struct Ride: Decodable, Hashable, Sendable {
    let tripId: String
    let headsign: String?
    let cancelled: Bool
    /// A bus or train that should have started by now with nothing
    /// reporting for it (never a tram, nor a cancelled trip).
    let untracked: Bool
    let depart: Departure
    let arrive: Arrival

    init(tripId: String, headsign: String? = nil, cancelled: Bool = false, untracked: Bool = false, depart: Departure, arrive: Arrival) {
        self.tripId = tripId
        self.headsign = headsign
        self.cancelled = cancelled
        self.untracked = untracked
        self.depart = depart
        self.arrive = arrive
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tripId = try container.decode(String.self, forKey: .tripId)
        headsign = try container.decodeIfPresent(String.self, forKey: .headsign)
        cancelled = try container.decodeIfPresent(Bool.self, forKey: .cancelled) ?? false
        untracked = try container.decodeIfPresent(Bool.self, forKey: .untracked) ?? false
        depart = try container.decode(Departure.self, forKey: .depart)
        arrive = try container.decode(Arrival.self, forKey: .arrive)
    }

    private enum CodingKeys: String, CodingKey {
        case headsign, cancelled, untracked, depart, arrive
        case tripId = "trip_id"
    }

    /// When a ride leaves `from`, with the board's delay and source.
    struct Departure: Decodable, Hashable, Sendable {
        let at: Date
        /// Seconds late (positive) or early.
        let delay: Int
        let source: DepartureSource

        init(at: Date, delay: Int = 0, source: DepartureSource) {
            self.at = at
            self.delay = delay
            self.source = source
        }

        /// An unknown source reads as timetable, as on the timeline.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            at = try container.decode(Date.self, forKey: .at)
            delay = try container.decodeIfPresent(Int.self, forKey: .delay) ?? 0
            source = DepartureSource(rawValue: try container.decodeIfPresent(String.self, forKey: .source) ?? "") ?? .timetable
        }

        private enum CodingKeys: String, CodingKey {
            case at, delay, source
        }
    }

    /// When a ride reaches `to`, where that time came from and what it
    /// rests on.
    struct Arrival: Decodable, Hashable, Sendable {
        let at: Date
        let source: DepartureSource
        let basis: Basis

        init(at: Date, source: DepartureSource, basis: Basis = .trip) {
            self.at = at
            self.source = source
            self.basis = basis
        }

        /// An unknown source reads as timetable and an unknown basis as a
        /// run time (written "~22:17"): neither claims more than it knows.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            at = try container.decode(Date.self, forKey: .at)
            source = DepartureSource(rawValue: try container.decodeIfPresent(String.self, forKey: .source) ?? "") ?? .timetable
            basis = Basis(rawValue: try container.decodeIfPresent(String.self, forKey: .basis) ?? "") ?? .runTime
        }

        private enum CodingKeys: String, CodingKey {
            case at, source, basis
        }

        /// A Luas forecast tram's arrival: its departure plus a timetabled
        /// ride time, so shown as "about".
        var isApproximate: Bool { basis == .runTime }
    }

    /// How an arrival was worked out.
    enum Basis: String, Sendable {
        /// The trip's own time at the stop.
        case trip
        /// A departure plus the timetabled ride of the nearest scheduled trip.
        case runTime = "run_time"
    }
}
