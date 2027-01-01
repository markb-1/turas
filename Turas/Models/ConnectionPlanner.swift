import Foundation

/// Pairs the legs of a saved journey's ways into connections, and judges
/// each change: is there enough spare time to make it, which ride it just
/// misses, what to take if it goes wrong, and which connection is best.
///
/// Pure: the journey cards re-run it on every 5 s tick against `now()`,
/// with the last answer of `/rides` for each leg. The one piece of state,
/// which changes were tight on the last run (`ChangeKey`), goes in and comes
/// back out, so a change does not flicker between tight and not.
///
/// Nothing here promises: bus predictions are only ~50-60% within a minute
/// at 5-12 min out, so a change needs more spare time the further off and
/// the less tracked the arriving ride is (`need`).
enum ConnectionPlanner {
    // MARK: - Input

    /// The last answer for one leg.
    struct Leg: Sendable {
        let rides: [Ride]
        let served: Bool
        let nextDeparture: Date?
        /// The leg's mode: a tram's change is judged by its own rule.
        let mode: TransportMode
        /// When the answer arrived: a connection from data over
        /// `staleAfter` old loses its verdicts.
        let fetchedAt: Date
        /// False when the server has no `/rides` (one from before journeys).
        let isSupported: Bool

        init(rides: [Ride], served: Bool = true, nextDeparture: Date? = nil, mode: TransportMode = .bus, fetchedAt: Date,
             isSupported: Bool = true) {
            self.isSupported = isSupported
            self.rides = rides
            self.served = served
            self.nextDeparture = nextDeparture
            self.mode = mode
            self.fetchedAt = fetchedAt
        }

        init(_ response: RidesResponse, fetchedAt: Date) {
            self.init(rides: response.rides, served: response.served, nextDeparture: response.nextDeparture,
                      mode: response.mode, fetchedAt: fetchedAt)
        }
    }

    /// One way of a journey: its legs in order, nil for a leg with no
    /// answer yet.
    struct Way: Sendable {
        let id: String
        let legs: [Leg?]
        /// Seconds to walk between leg i and leg i + 1; a missing one is 0.
        let walks: [TimeInterval]
        /// Seconds from where the user is to leg 1's stop (`startWalk`);
        /// nil when unknown, and then nothing has a leave time.
        let walkToStart: TimeInterval?
        /// The legs with no answer yet whose requests keep failing.
        let failingLegs: Set<Int>

        init(id: String, legs: [Leg?], walks: [TimeInterval], walkToStart: TimeInterval? = nil, failingLegs: Set<Int> = []) {
            self.failingLegs = failingLegs
            self.id = id
            self.legs = legs
            self.walks = walks
            self.walkToStart = walkToStart
        }

        func walk(after leg: Int) -> TimeInterval {
            walks.indices.contains(leg) ? max(0, walks[leg]) : 0
        }
    }

    // MARK: - Output

    /// What a change has going for it.
    enum Verdict: Equatable, Sendable {
        /// At least the spare time the change needs: "✓ 7 min to change".
        case enough
        /// Less: "Tight · 1 min · else the 08:24 tram".
        case tight
    }

    /// Why a change with some minutes to spare is still tight.
    enum TightReason: Equatable, Sendable {
        /// No vehicle reports for the arriving ride (no forecast, for a tram).
        case notTracked
        /// It is tracked, but its arrival is too far off to trust.
        case tooEarly
        /// It was tight and has barely cleared the need.
        case barely
    }

    /// The change from one ride to the next.
    struct Change: Equatable, Sendable {
        /// When the user can board the next ride: the arrival plus the walk.
        let ready: Date
        /// Spare time: the next ride's departure minus `ready`, never negative.
        let slack: TimeInterval
        /// The spare time this change wants (`need(for:now:)`).
        let need: TimeInterval
        /// Nil when the data is too old to judge: times only.
        let verdict: Verdict?
        /// The last ride leaving in the 3 minutes before `ready`: "misses the
        /// 21:54". Nil when there is none or no verdict.
        let missed: Ride?
        /// The ride after the one taken, to fall back on if this one goes.
        let fallback: Ride?

        /// Why a tight change is tight, when its minutes do not show it.
        var reason: TightReason?

        /// Whole minutes of spare time, rounded down.
        var slackMinutes: Int { Int(slack / 60) }
    }

    /// One way's rides, one per leg, and the changes between them.
    struct Connection: Identifiable, Equatable, Sendable {
        let wayId: String
        let rides: [Ride]
        /// `rides.count - 1` changes.
        let changes: [Change]
        /// Leg 1's departure less the walk to its stop; nil without a walk.
        let leaveBy: Date?
        /// For a tight connection, the arrival when its first tight change
        /// fails and the fallback is taken instead; nil otherwise (stale data
        /// included), or when the fallback connects to nothing.
        let ifMissed: Date?
        /// False when the data is over `staleAfter` old: no verdicts.
        let judged: Bool
        /// Each leg's mode.
        var modes: [TransportMode] = []

        var id: String { ([wayId] + rides.map(\.tripId)).joined(separator: "|") }
        var depart: Date { rides[0].depart.at }
        var arrive: Date { rides[rides.count - 1].arrive.at }
        var isTight: Bool { changes.contains { $0.verdict == .tight } }
        /// Legs that rest on the timetable alone (or on a vehicle that is
        /// not reporting).
        var uncertainLegs: Int { rides.filter { $0.untracked || $0.depart.source == .timetable }.count }
        /// A leg's bus or train should be running and nothing reports for it.
        var isMissing: Bool { rides.contains(where: \.untracked) }
        /// Bus and train legs known from trip updates, with no vehicle.
        var estimatedLegs: Int { rides.indices.filter { !rides[$0].untracked && rides[$0].depart.source == .realtime && modes[safe: $0] != .luas }.count }
        /// How unsure it is, least first: `best` and `beats` rank by the same.
        var doubt: (unsure: Int, estimated: Int) { (unsureLegs.count, estimatedLegs) }
        /// The bus and train legs nothing tracks (yet): each says so, and
        /// the connection is never sure, whatever its slack. A timetable
        /// tram is not held against it: trams keep time.
        var unsureLegs: [Int] {
            rides.indices.filter { (rides[$0].untracked || rides[$0].depart.source == .timetable) && modes[safe: $0] != .luas }
        }
        /// A connection to tick: judged, not tight, every bus and train tracked.
        var isSure: Bool { judged && !isTight && unsureLegs.isEmpty }
        /// The arrival is a Luas run time: written "~22:17".
        var arrivalIsApproximate: Bool { rides[rides.count - 1].arrive.isApproximate }
    }

    /// Why a way has no connection.
    enum EmptyReason: Equatable, Sendable {
        /// A leg has no answer yet.
        case waiting
        /// A leg's route no longer runs from its stop to the next: "This stop
        /// is no longer in the timetable · Edit".
        case notServed(leg: Int)
        /// Nothing on this leg in the window: "No 116 in the next 2 h", or
        /// with the next timetabled one, "no more today · next Mon 07:46".
        case noRides(leg: Int, next: Date?)
        /// The leg has rides, but none to take: the last that leaves before
        /// the user can be there, and those cancelled.
        case noneCatchable(leg: Int, tooLate: Date?, cancelled: [Date])
        /// The server has no journeys (`Leg.isSupported`).
        case unsupported
        /// A leg has never answered and its requests keep failing.
        case failed(leg: Int)

        /// The leg to name.
        var leg: Int? {
            switch self {
            case .notServed(let leg), .noRides(let leg, _), .noneCatchable(let leg, _, _), .failed(let leg): return leg
            case .waiting, .unsupported: return nil
            }
        }
    }

    struct WayPlan: Equatable, Sendable {
        let wayId: String
        /// By leg 1's departure.
        let connections: [Connection]
        /// Set when `connections` is empty.
        let empty: EmptyReason?
        /// When the way's oldest answer arrived, once it is over
        /// `staleAfter` old; nil while every leg is fresh.
        var staleSince: Date?
        /// The way's best connection: the journey's when it is this way's.
        var best: Connection?
        /// The one connection to show for the way: its best, else its first.
        var shown: Connection? { best ?? connections.first }
    }

    /// Identifies a change from one run to the next, for hysteresis.
    struct ChangeKey: Hashable, Sendable {
        let wayId: String
        /// The leg the change leaves (0 for leg 1 to leg 2).
        let leg: Int
        var arriving: String
        var departing: String
        /// The trams' departures: their IDs are ordinals and move up when
        /// the tram ahead leaves, so a tram is known by its time.
        var arrivingTram: Date?
        var departingTram: Date?

        /// The same change as `other`, a tram known by its time (forecasts
        /// come in whole minutes, so it wobbles; trams are 3 min or more apart).
        func matches(_ other: ChangeKey) -> Bool {
            func same(_ id: String, _ tram: Date?, _ otherId: String, _ otherTram: Date?) -> Bool {
                guard let tram, let otherTram else { return id == otherId }
                return abs(tram.timeIntervalSince(otherTram)) <= ConnectionPlanner.sameTram
            }
            return wayId == other.wayId && leg == other.leg && same(arriving, arrivingTram, other.arriving, other.arrivingTram)
                && same(departing, departingTram, other.departing, other.departingTram)
        }
    }

    struct Plan: Equatable, Sendable {
        let ways: [WayPlan]
        /// The best connection of all ways (`best(of:)`).
        let best: Connection?
        /// The changes judged tight this run: pass them back next run.
        let tight: Set<ChangeKey>

        /// The oldest answer of all ways, once it is too old to judge by.
        var staleSince: Date? { ways.compactMap(\.staleSince).min() }

        /// The connections to list, by arrival: the first `count` of each
        /// way, its `shown` one always among them.
        func rows(perWay count: Int) -> [Connection] {
            var listed = Set<String>()
            for way in ways {
                let first = Self.sorted(way.connections).prefix(count)
                listed.formUnion(first.map(\.id))
                if let shown = way.shown, !listed.contains(shown.id), let last = first.last {
                    listed.remove(last.id)
                    listed.insert(shown.id)
                }
            }
            return byArrival.filter { listed.contains($0.id) }
        }

        /// Every way's connections, by arrival, then the later leave.
        var byArrival: [Connection] { Self.sorted(ways.flatMap(\.connections)) }

        private static func sorted(_ connections: [Connection]) -> [Connection] {
            connections.sorted { $0.arrive != $1.arrive ? $0.arrive < $1.arrive : $0.depart > $1.depart }
        }
    }

    // MARK: - Rules

    /// A ride may still be caught up to this long after it leaves.
    static let catchable: TimeInterval = 30
    /// The window before `ready` in which a ride is "missed".
    static let missedWindow: TimeInterval = 3 * 60
    /// A change judged tight stays tight until its slack clears the need by this much.
    static let hysteresis: TimeInterval = 30
    /// Two forecasts within this are the same tram, whatever its number.
    static let sameTram: TimeInterval = 90
    /// Data older than this loses its verdicts.
    static let staleAfter: TimeInterval = 2 * 60
    /// Arrivals within this of the earliest count as a tie for best.
    static let bestTie: TimeInterval = 2 * 60
    /// A surer connection is preferred to the earliest when it arrives within this of it.
    static let surerWithin: TimeInterval = 10 * 60
    /// The user's own location sets the walk to leg 1 only within this.
    static let startWalkReach: Double = 2_000

    /// The spare time a change wants, from the arriving ride's source and how
    /// far off its arrival is. Rounded up from Dublin Bus's measured p90
    /// error (`/api/v1/accuracy`, 16-19 Dec 2026: 0-3 min out 111 s, 3-5 160 s,
    /// 5-7 196 s, 7-12 250 s, 12-20 340 s), where the median bus runs later
    /// than shown, the side that loses a connection: live under 3 min out 2
    /// min, 3-7 3, 7-12 4, beyond 6. A realtime time without a vehicle wants
    /// a minute more; a timetable time, or a ride nothing reports for, 6.
    static func need(source: DepartureSource, untracked: Bool, arrivingIn lead: TimeInterval) -> TimeInterval {
        let live: Int = switch max(0, lead) {
        case ..<(3 * 60): 2
        case ..<(7 * 60): 3
        case ..<(12 * 60): 4
        default: 6
        }
        let minutes = switch (untracked, source) {
        case (false, .live): live
        case (false, .realtime): live + 1
        default: 6
        }
        return TimeInterval(minutes * 60)
    }

    /// The need of a change after a tram, however far off: trams keep time
    /// well. 3 min for a forecast tram (a live departure plus the timetabled
    /// run time), 4 for one from the timetable past the forecast.
    static func tramNeed(_ ride: Ride) -> TimeInterval {
        ride.depart.source == .live && ride.arrive.basis == .runTime ? 3 * 60 : 4 * 60
    }

    /// The need of a change after `ride` on a leg of `mode`, judged at `now`.
    static func need(after ride: Ride, mode: TransportMode, now: Date) -> TimeInterval {
        if mode == .luas { return tramNeed(ride) }
        return need(source: ride.arrive.source, untracked: ride.untracked, arrivingIn: ride.arrive.at.timeIntervalSince(now))
    }

    /// Seconds to walk to leg 1's stop: from the user's location when known
    /// (pass nil unless location is authorised) and within 2 km, by the same
    /// road factor and pace as route focus, rounded up to a minute; else the
    /// way's saved walk.
    static func startWalk(metresFromUser: Double?, saved: TimeInterval?) -> TimeInterval? {
        guard let metres = metresFromUser, metres >= 0, metres <= startWalkReach else { return saved }
        let minutes = (metres * GeoUtils.roadFactor / GeoUtils.walkingSpeedMps / 60).rounded(.up)
        return max(1, minutes) * 60
    }

    // MARK: - Planning

    /// Plans every way of a journey and picks the best connection.
    static func plan(_ ways: [Way], now: Date, wasTight: Set<ChangeKey> = []) -> Plan {
        var tight = Set<ChangeKey>()
        var plans = ways.map { way in
            let (plan, wayTight) = self.plan(way, now: now, wasTight: wasTight)
            tight.formUnion(wayTight)
            return plan
        }
        let best = best(of: plans.flatMap(\.connections))
        // The best way's card shows the journey's best, not its own (each is
        // measured from its own earliest arrival).
        if let best, let index = plans.firstIndex(where: { $0.wayId == best.wayId }) { plans[index].best = best }
        return Plan(ways: plans, best: best, tight: tight)
    }

    /// Plans one way: for each catchable ride of leg 1, the first ride of
    /// each later leg that leaves once the user can be there.
    static func plan(_ way: Way, now: Date, wasTight: Set<ChangeKey> = []) -> (WayPlan, Set<ChangeKey>) {
        var staleSince: Date?
        func empty(_ reason: EmptyReason) -> (WayPlan, Set<ChangeKey>) {
            (WayPlan(wayId: way.id, connections: [], empty: reason, staleSince: staleSince), [])
        }
        guard !way.legs.isEmpty else { return empty(.waiting) }
        let loaded = way.legs.compactMap { $0 }
        guard loaded.count == way.legs.count else {
            return empty(way.legs.indices.first { way.legs[$0] == nil && way.failingLegs.contains($0) }.map { .failed(leg: $0) } ?? .waiting)
        }
        if loaded.contains(where: { !$0.isSupported }) { return empty(.unsupported) }
        if let leg = loaded.firstIndex(where: { !$0.served }) { return empty(.notServed(leg: leg)) }

        let oldest = loaded.map(\.fetchedAt).min() ?? now
        let judged = now.timeIntervalSince(oldest) <= staleAfter
        staleSince = judged ? nil : oldest
        let legs = loaded.map { leg in
            leg.rides.enumerated().filter { !$0.element.cancelled }
                .sorted { $0.element.depart.at != $1.element.depart.at ? $0.element.depart.at < $1.element.depart.at : $0.offset < $1.offset }
                .map(\.element)
        }
        let earliest = now.addingTimeInterval(-catchable)
        func isCatchable(_ ride: Ride) -> Bool {
            ride.depart.at.addingTimeInterval(-(way.walkToStart ?? 0)) >= earliest
        }
        let firsts = legs[0].filter(isCatchable)
        guard !firsts.isEmpty else {
            let tooLate = legs[0].last { $0.depart.at >= earliest }?.depart.at
            let cancelled = loaded[0].rides.filter { $0.cancelled && isCatchable($0) }.map(\.depart.at).sorted()
            guard tooLate == nil, cancelled.isEmpty else { return empty(.noneCatchable(leg: 0, tooLate: tooLate, cancelled: cancelled)) }
            return empty(.noRides(leg: 0, next: loaded[0].nextDeparture))
        }

        var candidates: [Candidate] = []
        var broke: (leg: Int, ready: Date)?
        for first in firsts {
            switch chain(from: first, leg: 0, legs: legs, way: way) {
            case .broke(let leg, let ready):
                if broke == nil { broke = (leg, ready) }
            case .rides(let rides):
                let changes = (0..<(rides.count - 1)).map { leg in
                    judge(rides[leg], then: rides[leg + 1], leg: leg, mode: loaded[leg].mode, nextMode: loaded[leg + 1].mode, legs: legs, way: way, now: now, wasTight: wasTight, judged: judged)
                }
                let firstTight = judged ? changes.firstIndex { $0.tight } : nil
                let connection = Connection(
                    wayId: way.id,
                    rides: rides,
                    changes: changes.map(\.change),
                    leaveBy: way.walkToStart.map { first.depart.at.addingTimeInterval(-$0) },
                    ifMissed: firstTight.flatMap { leg in ifMissed(rides: rides, change: changes[leg].change, leg: leg, legs: legs, way: way) },
                    judged: judged,
                    modes: loaded.map(\.mode)
                )
                candidates.append(Candidate(connection: connection, tight: changes.filter(\.tight)))
            }
        }
        guard !candidates.isEmpty else {
            guard let (leg, ready) = broke else { return empty(.noRides(leg: 0, next: nil)) }
            let cancelled = loaded[leg].rides.filter { $0.cancelled && $0.depart.at >= ready }.map(\.depart.at).sorted()
            guard cancelled.isEmpty else { return empty(.noneCatchable(leg: leg, tooLate: nil, cancelled: cancelled)) }
            return empty(.noRides(leg: leg, next: loaded[leg].nextDeparture))
        }
        let connections = dropSameResult(candidates).map(\.connection)
        return (WayPlan(wayId: way.id, connections: connections, empty: nil, staleSince: staleSince, best: best(of: connections)),
                Set(candidates.flatMap(\.tight).map(\.key)))
    }

    /// The best connection, of those judged and not tight; one with a bus
    /// that should be out and is not reporting only when there is no other.
    /// Of those arriving within 10 min of the earliest, the surest (fewest
    /// bus and train legs on the timetable alone, then fewest estimated).
    /// Of the equally sure, the earliest arrival; within 2 min of it a tie,
    /// which goes to fewer timetable legs of any mode, then the later leave.
    /// A tight connection is never best, even arriving earlier: it shows
    /// above the best, marked, with what missing it costs (`ifMissed`).
    static func best(of connections: [Connection]) -> Connection? {
        let possible = connections.filter { $0.judged && !$0.isTight }
        let present = possible.filter { !$0.isMissing }
        let pool = present.isEmpty ? possible : present
        guard let earliest = pool.map(\.arrive).min() else { return nil }
        let near = pool.filter { $0.arrive <= earliest.addingTimeInterval(surerWithin) }
        guard let least = near.map(\.doubt).min(by: <) else { return nil }
        let surest = near.filter { $0.doubt == least }
        guard let first = surest.map(\.arrive).min() else { return nil }
        return surest.filter { $0.arrive <= first.addingTimeInterval(bestTie) }.min { a, b in
            if a.uncertainLegs != b.uncertainLegs { return a.uncertainLegs < b.uncertainLegs }
            let (leaveA, leaveB) = (a.leaveBy ?? a.depart, b.leaveBy ?? b.depart)
            if leaveA != leaveB { return leaveA > leaveB }
            return a.arrive < b.arrive
        }
    }

    // MARK: - Private

    private enum Chain {
        case rides([Ride])
        /// No ride of this leg leaves after the user can be there.
        case broke(leg: Int, ready: Date)
    }

    /// Rides from `ride` (on `leg`) to the last leg, each the first that
    /// leaves once the user is ready for it.
    private static func chain(from ride: Ride, leg: Int, legs: [[Ride]], way: Way) -> Chain {
        var rides = [ride]
        for next in (leg + 1)..<legs.count {
            let ready = rides[rides.count - 1].arrive.at.addingTimeInterval(way.walk(after: next - 1))
            guard let taken = legs[next].first(where: { $0.depart.at >= ready }) else { return .broke(leg: next, ready: ready) }
            rides.append(taken)
        }
        return .rides(rides)
    }

    private struct Judged {
        let change: Change
        let key: ChangeKey
        let tight: Bool
    }

    /// A connection and its tight changes (known even when the data is too
    /// old to say so).
    private struct Candidate {
        let connection: Connection
        let tight: [Judged]

        var last: Ride { connection.rides[connection.rides.count - 1] }
        /// The least to spare of its tight changes.
        var tightSlack: TimeInterval { tight.map(\.change.slack).min() ?? .infinity }
    }

    private static func judge(_ ride: Ride, then next: Ride, leg: Int, mode: TransportMode, nextMode: TransportMode, legs: [[Ride]], way: Way, now: Date,
                              wasTight: Set<ChangeKey>, judged: Bool) -> Judged {
        let ready = ride.arrive.at.addingTimeInterval(way.walk(after: leg))
        let slack = max(0, next.depart.at.timeIntervalSince(ready))
        let need = Self.need(after: ride, mode: mode, now: now)
        let key = ChangeKey(wayId: way.id, leg: leg, arriving: ride.tripId, departing: next.tripId,
                            arrivingTram: mode == .luas ? ride.depart.at : nil, departingTram: nextMode == .luas ? next.depart.at : nil)
        let tight = slack < need || (slack < need + hysteresis && wasTight.contains { $0.matches(key) })
        let candidates = legs[leg + 1]
        let missed = candidates.last { $0.depart.at < ready && $0.depart.at >= ready.addingTimeInterval(-missedWindow) }
        let fallback = candidates.firstIndex(of: next).flatMap { candidates.indices.contains($0 + 1) ? candidates[$0 + 1] : nil }
        return Judged(
            change: Change(ready: ready, slack: slack, need: need, verdict: judged ? (tight ? .tight : .enough) : nil,
                           missed: judged ? missed : nil, fallback: fallback,
                           reason: judged && tight ? tightReason(ride, mode: mode, slack: slack, need: need) : nil),
            key: key,
            tight: tight
        )
    }

    /// Why a change is tight, when its minutes do not say it: another row
    /// may show the same minutes as enough.
    private static func tightReason(_ ride: Ride, mode: TransportMode, slack: TimeInterval, need: TimeInterval) -> TightReason? {
        if slack >= need { return .barely }
        if mode == .luas {
            return need > 3 * 60 && slack >= 3 * 60 ? .notTracked : nil
        }
        if ride.untracked || ride.arrive.source != .live { return slack >= 2 * 60 ? .notTracked : nil }
        return slack >= 3 * 60 ? .tooEarly : nil
    }

    /// The arrival when the change after `rides[leg]` fails and its
    /// fallback is taken, the later legs paired from there.
    private static func ifMissed(rides: [Ride], change: Change, leg: Int, legs: [[Ride]], way: Way) -> Date? {
        guard let fallback = change.fallback,
              case .rides(let rest) = chain(from: fallback, leg: leg + 1, legs: legs, way: way) else { return nil }
        return rest[rest.count - 1].arrive.at
    }

    /// Of the connections reaching the same last ride, keeps those no other
    /// one beats. A later leave replaces an earlier one (same result, less
    /// waiting) only when it is no less certain and its verdict no worse; of
    /// two tight ones, the one with more to spare stays. When one is surer
    /// and the other roomier, both do.
    private static func dropSameResult(_ candidates: [Candidate]) -> [Candidate] {
        var kept: [Candidate] = []
        for later in candidates {
            let rivals = kept.filter { $0.last == later.last }
            if rivals.contains(where: { !beats(later, $0) && beats($0, later) }) { continue }
            kept.removeAll { $0.last == later.last && beats(later, $0) }
            kept.append(later)
        }
        return kept
    }

    /// No less certain (live, then estimated, then timetable, by bus and
    /// train legs only; a missing bus is worse than all), no worse a verdict,
    /// and when both are tight, no less to spare.
    private static func beats(_ a: Candidate, _ b: Candidate) -> Bool {
        guard a.connection.doubt <= b.connection.doubt, !a.connection.isMissing || b.connection.isMissing else { return false }
        if a.tight.isEmpty { return true }
        return !b.tight.isEmpty && a.tightSlack >= b.tightSlack
    }
}
