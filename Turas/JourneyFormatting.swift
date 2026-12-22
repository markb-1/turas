import Foundation

/// Text for journey cards and the journey view (unit tested). Clock times
/// are Dublin's, whatever the device says: they are the timetable's.
enum JourneyFormatting {
    private static let dublin = TimeZone(identifier: "Europe/Dublin") ?? .current

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_IE")
        formatter.timeZone = dublin
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_IE")
        formatter.timeZone = dublin
        formatter.dateFormat = "EEE HH:mm"
        return formatter
    }()

    /// "21:49".
    static func clock(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    /// "~22:17" for a Luas run time, else "22:17".
    static func clock(_ date: Date, approximate: Bool) -> String {
        approximate ? "~" + clock(date) : clock(date)
    }

    /// The journey view's heading clock: "Mon 07:24".
    static func dayAndClock(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }

    /// "leave now", "leave in 6 min", or past an hour "leave 07:27".
    static func leaveText(_ leaveBy: Date, now: Date) -> String {
        let minutes = DepartureFormatting.wholeMinutes(until: leaveBy, now: now)
        if minutes < 1 { return "leave now" }
        if minutes >= 60 { return "leave \(clock(leaveBy))" }
        return "leave in \(minutes) min"
    }

    /// What a route is called in a sentence: "14 bus", "Green Line", "DART".
    static func spokenRoute(_ name: String, mode: TransportMode) -> String {
        switch mode {
        case .bus: return "\(name) bus"
        case .luas: return name.hasSuffix("Line") ? name : "\(name) Line"
        case .train: return RouteName.display(name)
        }
    }

    /// "tram", "bus" or "train": what was missed.
    static func vehicleNoun(_ mode: TransportMode) -> String {
        switch mode {
        case .bus: return "bus"
        case .luas: return "tram"
        case .train: return "train"
        }
    }

    /// The change that speaks for the connection: the first tight one, else
    /// the one with least to spare.
    static func decidingChange(_ connection: ConnectionPlanner.Connection) -> ConnectionPlanner.Change? {
        connection.changes.first { $0.verdict == .tight } ?? connection.changes.min { $0.slack < $1.slack }
    }

    /// What to say of a bus or train leg nothing tracks: "no bus reporting"
    /// (it should have started), "bus not tracked yet" (only its timetable
    /// time is known). The route's name when the way has another of its mode.
    static func trackingNote(_ connection: ConnectionPlanner.Connection, leg: Int, way: Journey.Way) -> String? {
        guard connection.unsureLegs.contains(leg), let ride = connection.rides[safe: leg], let mode = way.legs[safe: leg]?.mode else { return nil }
        let isOnly = way.legs.filter { $0.mode == mode }.count == 1
        let name = isOnly ? vehicleNoun(mode) : RouteName.display(way.legs[leg].route.name)
        return ride.untracked ? "no \(name) reporting" : "\(name) not tracked yet"
    }

    /// Why a tight change is tight, when its minutes do not show it.
    private static func reasonText(_ reason: ConnectionPlanner.TightReason, mode: TransportMode) -> String {
        switch reason {
        case .notTracked: return mode == .luas ? "tram not forecast yet" : "\(vehicleNoun(mode)) not tracked yet"
        case .tooEarly: return "too early to be sure"
        case .barely: return "only just enough"
        }
    }

    /// "else the 22:09 tram" (`short`: "else the 22:09"), or that there is
    /// none: `/rides` looks 150 minutes ahead.
    private static func elseText(_ change: ConnectionPlanner.Change, mode: TransportMode, short: Bool = false) -> String {
        guard let fallback = change.fallback else { return "no later \(vehicleNoun(mode)) in the next 2 h" }
        return "else the \(clock(fallback.depart.at))" + (short ? "" : " \(vehicleNoun(mode))")
    }

    /// The verdict line: "misses the 21:54 · 5 min to change", "Tight · 6 min
    /// · bus not tracked yet · else the 22:09 tram", "No bus reporting · 5
    /// min to change". `short` leaves the fallback's mode out. Nil when there
    /// is nothing to judge by (data too old: `staleText`).
    static func verdictText(_ connection: ConnectionPlanner.Connection, way: Journey.Way, short: Bool = false) -> String? {
        guard connection.judged else { return nil }
        let change = decidingChange(connection)
        // The leg a tight change waits for explains it, after its minutes.
        let tightLeg = change?.verdict == .tight ? connection.changes.firstIndex { $0 == change } : nil
        var parts = connection.rides.indices.filter { $0 != tightLeg }.compactMap { trackingNote(connection, leg: $0, way: way) }
        guard let change else { return parts.isEmpty ? nil : sentence(parts) }
        if let missed = connection.changes.compactMap(\.missed).first {
            parts.append("misses the \(clock(missed.depart.at))")
        }
        switch change.verdict {
        case .tight:
            let leg = tightLeg ?? 0
            parts.append("Tight · \(change.slackMinutes) min")
            if let why = trackingNote(connection, leg: leg, way: way) ?? change.reason.map({ reasonText($0, mode: way.legs[safe: leg]?.mode ?? .bus) }) {
                parts.append(why)
            }
            parts.append(elseText(change, mode: way.legs[safe: leg + 1]?.mode ?? .bus, short: short))
        case .enough, nil:
            parts.append("\(change.slackMinutes) min to change")
        }
        return sentence(parts)
    }

    /// "No bus reporting · …": a note that comes first starts the line.
    private static func sentence(_ parts: [String]) -> String {
        let text = parts.joined(separator: " · ")
        guard let first = parts.first, first.hasPrefix("no ") || first.hasSuffix("not tracked yet") else { return text }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Why a way has nothing: "Loading…", "This stop is no longer in the
    /// timetable", "No more today · next Mon 07:46", "None in the next 2 h ·
    /// next 23:40", "No 116 in the next 2 h", "Too late to catch the 07:47
    /// bus", "The 07:47 bus is cancelled".
    static func emptyText(_ reason: ConnectionPlanner.EmptyReason, way: Journey.Way, now: Date) -> String {
        switch reason {
        case .failed:
            return "Couldn't refresh"
        case .unsupported:
            return "Journeys need a server update"
        case .noneCatchable(let leg, let tooLate, let cancelled):
            let noun = vehicleNoun(way.legs[safe: leg]?.mode ?? .bus)
            var parts: [String] = []
            if let tooLate { parts.append("Too late to catch the \(clock(tooLate)) \(noun)") }
            if let first = cancelled.first {
                let one = parts.isEmpty ? "The \(clock(first)) \(noun)" : "the \(clock(first))"
                parts.append(cancelled.count == 1 ? "\(one) is cancelled" : "\(one) and the next \(cancelled.count - 1 == 1 ? "one" : String(cancelled.count - 1)) are cancelled")
            }
            return parts.joined(separator: " · ")
        case .waiting:
            return "Loading…"
        case .notServed:
            return "This stop is no longer in the timetable"
        case .noRides(let leg, let next):
            guard let next else {
                let name = way.legs.indices.contains(leg) ? RouteName.display(way.legs[leg].route.name) : "ride"
                return leg == 0 ? "No \(name) in the next 2 h" : "No \(name) to change to in the next 2 h"
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = dublin
            if calendar.isDate(next, inSameDayAs: now) {
                return "None in the next 2 h · next \(clock(next))"
            }
            return "No more today · next \(dayAndClock(next))"
        }
    }

    /// In place of a verdict once a way's times are too old to judge.
    static func staleText(since: Date, now: Date) -> String {
        let updated = ArrivalFormatting.updatedText(since: since, now: now)
        return "Couldn't refresh · \(updated.prefix(1).lowercased())\(updated.dropFirst())"
    }

    // MARK: - VoiceOver

    /// `emptyText` read alone, without the badge that names the route.
    static func emptyLabel(_ reason: ConnectionPlanner.EmptyReason, way: Journey.Way, now: Date) -> String {
        let text = emptyText(reason, way: way, now: now)
        // "No 116 in the next 2 h" names it already.
        if case .noRides(_, nil) = reason { return text }
        guard let leg = reason.leg.flatMap({ way.legs[safe: $0] }) else { return text }
        let spoken = text.prefix(1).lowercased() + text.dropFirst().replacingOccurrences(of: " · ", with: ", ")
        return "\(spokenRoute(leg.route.name, mode: leg.mode)), \(spoken)"
    }

    /// One connection as one sentence: "Best way to St. Stephen's Green, via
    /// Dundrum Luas: leave in 6 minutes. 14 bus at 21:49, live, 8 minutes
    /// late, reaches Dundrum Luas at 21:54. Misses the 21:54 tram. Green Line
    /// at 22:02, 5 minutes to change. Arrive about 22:17."
    static func accessibilityLabel(_ connection: ConnectionPlanner.Connection, way: Journey.Way, journeyName: String,
                                   isBest: Bool, now: Date) -> String {
        // "To St. Stephen's Green" is the usual name: "Best way to St. Stephen's Green".
        let destination = journeyName.hasPrefix("To ") ? String(journeyName.dropFirst(3)) : journeyName
        var text = isBest ? "Best way to \(destination), \(way.label)" : "\(way.label.prefix(1).uppercased())\(way.label.dropFirst())"
        if let leaveBy = connection.leaveBy, !connection.judged {
            text += ": leave at \(clock(leaveBy))." // old times are not counted down to
        } else if let leaveBy = connection.leaveBy {
            let minutes = DepartureFormatting.wholeMinutes(until: leaveBy, now: now)
            text += minutes < 1 ? ": leave now." : minutes >= 60 ? ": leave at \(clock(leaveBy))." : ": leave in \(minutes == 1 ? "1 minute" : "\(minutes) minutes")."
        } else {
            text += "."
        }
        for (index, ride) in connection.rides.enumerated() where way.legs.indices.contains(index) {
            let leg = way.legs[index]
            if index > 0, let change = connection.changes[safe: index - 1], connection.judged, let missed = change.missed {
                text += " Misses the \(clock(missed.depart.at)) \(vehicleNoun(leg.mode))."
            }
            text += " \(spokenRoute(leg.route.name, mode: leg.mode)) at \(clock(ride.depart.at))"
            if connection.judged {
                text += ride.untracked ? ", no \(vehicleNoun(leg.mode)) reporting" : ", \(spokenSource(ride.depart.source))"
            }
            if connection.judged, ride.depart.source != .timetable, ride.depart.delay >= DepartureFormatting.lateThreshold {
                text += ", \(ride.depart.delay / 60) minutes late"
            }
            if index > 0, let change = connection.changes[safe: index - 1], connection.judged {
                let minutes = change.slackMinutes == 1 ? "1 minute" : "\(change.slackMinutes) minutes"
                if change.verdict == .tight {
                    text += ", tight, \(minutes) to change"
                    if let reason = change.reason { text += ", \(reasonText(reason, mode: way.legs[index - 1].mode))" }
                    text += ", " + elseText(change, mode: leg.mode)
                } else {
                    text += ", \(minutes) to change"
                }
            }
            if index < connection.rides.count - 1 {
                text += ", reaches \(leg.to.name) at \(spokenClock(ride.arrive))"
            }
            text += "."
        }
        text += " Arrive \(spokenClock(connection.rides[connection.rides.count - 1].arrive))."
        return text
    }

    /// "about 22:17" for a run time, else "22:17".
    private static func spokenClock(_ arrival: Ride.Arrival) -> String {
        arrival.isApproximate ? "about \(clock(arrival.at))" : clock(arrival.at)
    }

    private static func spokenSource(_ source: DepartureSource) -> String {
        switch source {
        case .live: return "live"
        case .realtime: return "estimated"
        case .timetable: return "scheduled"
        }
    }
}

/// A way's bar on the journey card's shared time axis: walks dotted, rides
/// in the line colour, waits pale.
enum JourneyBar {
    enum Kind: Equatable {
        case walk
        case ride(leg: Int)
        case wait
    }

    struct Segment: Equatable {
        let kind: Kind
        let start: Date
        let end: Date
    }

    /// The connection's segments from the walk to leg 1 (or its departure)
    /// to the arrival, each clipped to begin no earlier than `now`.
    static func segments(_ connection: ConnectionPlanner.Connection, walks: [TimeInterval], now: Date) -> [Segment] {
        var segments: [Segment] = []
        func add(_ kind: Kind, _ start: Date, _ end: Date) {
            let start = max(start, now)
            if end > start { segments.append(Segment(kind: kind, start: start, end: end)) }
        }
        if let leaveBy = connection.leaveBy {
            add(.walk, leaveBy, connection.rides[0].depart.at)
        }
        for (index, ride) in connection.rides.enumerated() {
            if index > 0 {
                let arrived = connection.rides[index - 1].arrive.at
                let ready = arrived.addingTimeInterval(walks.indices.contains(index - 1) ? walks[index - 1] : 0)
                add(.walk, arrived, min(ready, ride.depart.at))
                add(.wait, ready, ride.depart.at)
            }
            add(.ride(leg: index), ride.depart.at, ride.arrive.at)
        }
        return segments
    }

    /// Where a time falls on an axis from `start` to `end`, 0 to 1.
    static func fraction(_ date: Date, start: Date, end: Date) -> Double {
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(start) / span))
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
