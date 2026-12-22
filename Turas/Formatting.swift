import Foundation

/// Text for timeline rows.
enum DepartureFormatting {
    /// How often the views re-format shown times, in seconds: a countdown
    /// lags the clock by at most this. Each tick reads the model's clock, so
    /// freshly polled rows are formatted against the current time too.
    static let tick: TimeInterval = 5

    /// The big first time: "Due", "1 min", "14 min".
    static func firstTimeText(at date: Date, now: Date) -> String {
        let minutes = wholeMinutes(until: date, now: now)
        if minutes < 1 { return "Due" }
        return "\(minutes) min"
    }

    /// Later times are just the minutes: "14", "27"; "Due" under a minute.
    static func laterTimeText(at date: Date, now: Date) -> String {
        let minutes = wholeMinutes(until: date, now: now)
        if minutes < 1 { return "Due" }
        return "\(minutes)"
    }

    /// A realtime or live time at least this many seconds late shows it.
    static let lateThreshold = 120

    /// Whole minutes late, rounded down, for a realtime or live time at
    /// least 2 minutes late; nil when on time, early, cancelled or
    /// timetable-only (a scheduled time has no delay to report).
    static func lateMinutes(_ time: DepartureTime) -> Int? {
        guard !time.cancelled, time.source != .timetable, time.delay >= lateThreshold else { return nil }
        return time.delay / 60
    }

    /// The same for a route focus arrival. Without the server's source
    /// (an older server) any delay it sent counts.
    static func lateMinutes(_ arrival: StopArrival) -> Int? {
        guard !arrival.isCancelled, arrival.reportedSource != .timetable, arrival.delay >= lateThreshold else { return nil }
        return arrival.delay / 60
    }

    /// "3 min late".
    static func lateText(minutes: Int) -> String {
        "\(minutes) min late"
    }

    /// "90 m" or "1.3 km".
    static func distanceText(metres: Int) -> String {
        if metres < 1000 { return "\(metres) m" }
        return "\(kilometres(metres)) km"
    }

    /// Kilometres to one decimal, rounding half up on whole metres ("1.3" for
    /// 1250 m; `%.1f` alone would give "1.2" through binary rounding).
    static func kilometres(_ metres: Int) -> String {
        String(format: "%.1f", (Double(metres) / 100).rounded() / 10)
    }

    /// "4 min walk".
    static func walkText(minutes: Int) -> String {
        "\(minutes) min walk"
    }

    static func wholeMinutes(until date: Date, now: Date) -> Int {
        Int(date.timeIntervalSince(now) / 60)
    }
}

/// The times worth showing at a moment. The server can send a realtime or
/// live time up to a minute in the past, and rows kept after a failed
/// refresh age, so each render drops what has left.
enum Upcoming {
    /// A time further in the past than this has left.
    static let grace: TimeInterval = 30

    static func isUpcoming(_ date: Date, now: Date) -> Bool {
        date.timeIntervalSince(now) >= -grace
    }

    /// Each row without its departed times, rows with none left hidden,
    /// re-sorted by the first remaining time (stable, as the server sends them).
    static func departures(_ rows: [NearbyDeparture], now: Date) -> [NearbyDeparture] {
        let kept = rows.compactMap { row -> NearbyDeparture? in
            let times = row.times.filter { isUpcoming($0.at, now: now) }
            guard !times.isEmpty else { return nil }
            return NearbyDeparture(route: row.route, agencyId: row.agencyId, direction: row.direction, headsign: row.headsign,
                                   stopId: row.stopId, distanceM: row.distanceM, times: times)
        }
        return kept.enumerated()
            .sorted { ($0.element.times[0].at, $0.offset) < ($1.element.times[0].at, $1.offset) }
            .map(\.element)
    }

    /// Route focus's arrivals without the departed ones.
    static func arrivals(_ arrivals: [StopArrival], now: Date) -> [StopArrival] {
        arrivals.filter { isUpcoming($0.predictedArrival, now: now) }
    }
}

/// User-facing text for server and network errors, shared by the models.
enum ServerErrorText {
    static func message(for error: Error) -> String {
        if let serverError = error as? TurasServerError {
            switch serverError {
            case .httpError(let code):
                switch code {
                case 401, 403:
                    return "API key issue. Check configuration."
                case 429:
                    return "Too many requests. Retrying..."
                case 503:
                    return "Server is starting up. Retrying..."
                case 500...:
                    return "Service temporarily unavailable. Retrying..."
                default:
                    return "Network error (\(code)). Check your connection."
                }
            case .needsServerUpdate:
                return "Journeys need a server update."
            case .invalidURL, .invalidResponse:
                return "Server error. Retrying..."
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                return "No internet connection. Check your network."
            default:
                // Timed out, refused, ...: the phone may well be online.
                return "Can't reach Turas. Retrying..."
            }
        }
        return "Something went wrong. Retrying..."
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        return (error as? URLError)?.code == .cancelled
    }
}

/// When the shown data was fetched, kept out of the views so it can be tested.
enum ArrivalFormatting {
    /// "Updated just now", "Updated 12s ago", "Updated 3 min ago".
    static func updatedText(since date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 5 { return "Updated just now" }
        if seconds < 60 { return "Updated \(seconds)s ago" }
        return "Updated \(seconds / 60) min ago"
    }
}

/// A route's name as shown and spoken.
enum RouteName {
    /// The timetable files InterCity and other unnamed trains under "rail".
    static func display(_ name: String) -> String {
        name == "rail" ? TransportMode.train.label : name
    }
}

/// VoiceOver labels.
enum AccessibilityText {
    /// "Bus 39A heading north", or "Bus 39A" without a bearing.
    static func vehicle(mode: TransportMode, routeId: String, bearing: Float?) -> String {
        let name = RouteName.display(routeId)
        let label = name == mode.label ? name : "\(mode.label) \(name)"
        guard let bearing else { return label }
        return "\(label) heading \(GeoUtils.compassDirection(forBearing: Double(bearing)))"
    }

    /// "Route 39A", or "Route 220, Bus Éireann" when an operator is given.
    static func route(name: String, operatorName: String? = nil) -> String {
        let display = RouteName.display(name)
        let label = display == name ? "Route \(name)" : display // "Train", not "Route Train"
        guard let operatorName, !operatorName.isEmpty else { return label }
        return "\(label), \(operatorName)"
    }

    /// "90 metres" or "1.3 kilometres".
    static func distance(metres: Int) -> String {
        metres < 1000 ? "\(metres) metres" : "\(DepartureFormatting.kilometres(metres)) kilometres"
    }

    /// "Stop, Parnell Square West".
    static func stop(name: String) -> String {
        "Stop, \(name)"
    }

    /// "3 stops: College Green, Dame Street, Trinity College".
    static func stops(names: [String]) -> String {
        "\(names.count) stops: \(names.joined(separator: ", "))"
    }

    /// "To Ongar, in 5 minutes, live, 2 minutes late".
    static func arrival(_ arrival: StopArrival, now: Date) -> String {
        var parts: [String] = []
        if let headsign = arrival.headsign, !headsign.isEmpty {
            parts.append("To \(headsign)")
        }
        if arrival.isCancelled {
            parts.append("cancelled")
            return parts.joined(separator: ", ")
        }
        let minutes = DepartureFormatting.wholeMinutes(until: arrival.predictedArrival, now: now)
        if minutes < 1 {
            parts.append("due now")
        } else {
            parts.append(minutes == 1 ? "in 1 minute" : "in \(minutes) minutes")
        }
        parts.append(source(arrival.source).lowercased())
        if let late = DepartureFormatting.lateMinutes(arrival) {
            parts.append("\(late) minutes late") // at least 2, as in the timeline
        }
        return parts.joined(separator: ", ")
    }

    /// "Live", "Estimated" or "Scheduled", in every list of times.
    private static func source(_ source: DepartureSource) -> String {
        switch source {
        case .live: return "Live"
        case .realtime: return "Estimated"
        case .timetable: return "Scheduled"
        }
    }

    /// One label per timeline row: "39A to Ongar from College Green, 90
    /// metres. Live, 2 minutes, then 14 and 27 minutes." A late first time
    /// adds "…, 2 minutes, 3 minutes late, then …". Without a stop
    /// name (the stop view's rows): "39A to Ongar. Live, 2 minutes, …"
    /// Without a distance (a saved route with no location): "… from College Green. …"
    static func departure(_ departure: NearbyDeparture, stopName: String?, now: Date, showsDistance: Bool = true) -> String {
        let route = RouteName.display(departure.route)
        let isKnown = departure.destination != NearbyDeparture.unknownDestination
        var label = isKnown ? "\(route) to \(departure.destination)" : "\(route), destination unknown"
        if let stopName {
            label += "\(isKnown ? "" : ",") from \(stopName)"
            if showsDistance {
                label += ", \(distance(metres: departure.distanceM))"
            }
        }
        label += ". "

        guard let first = departure.times.first else {
            return label + "No times."
        }
        let source = first.cancelled ? "Cancelled" : source(first.source)
        var text = label + "\(source), \(minutesPhrase(until: first.at, now: now))"
        if let late = DepartureFormatting.lateMinutes(first) {
            text += ", \(late) minutes late" // at least 2
        }

        let later = departure.times.dropFirst()
        if !later.isEmpty {
            let parts = later.map { time -> String in
                let minutes = DepartureFormatting.wholeMinutes(until: time.at, now: now)
                let part = minutes < 1 ? "due now" : "\(minutes)"
                return time.cancelled ? "\(part) cancelled" : part
            }
            // A lone later time takes its own unit ("1 minute", none for "due now").
            let lone = later.count == 1 ? later.first.map { DepartureFormatting.wholeMinutes(until: $0.at, now: now) } : nil
            let unit = lone.map { $0 < 1 ? "" : ($0 == 1 ? " minute" : " minutes") } ?? " minutes"
            text += ", then \(parts.joined(separator: " and "))\(unit)"
        }
        return text + "."
    }

    /// A saved stop's row: "College Green, Stop 400 · 120 m. 39A to Ongar,
    /// live, 2 minutes. 46A to Dún Laoghaire, scheduled, 8 minutes." `status`
    /// stands in for the times when there are none.
    static func savedStop(name: String, caption: String?, departures: [NearbyDeparture], status: String?, now: Date) -> String {
        var label = name
        if let caption { label += ", \(caption)" }
        label += "."
        if let status { return label + " \(status)." }
        for departure in departures {
            guard let first = departure.times.first else { continue }
            let route = RouteName.display(departure.route)
            let to = departure.destination == NearbyDeparture.unknownDestination ? route : "\(route) to \(departure.destination)"
            let source = first.cancelled ? "cancelled" : source(first.source).lowercased()
            label += " \(to), \(source), \(minutesPhrase(until: first.at, now: now))."
        }
        return label
    }

    /// "due now", "1 minute", "14 minutes".
    private static func minutesPhrase(until date: Date, now: Date) -> String {
        let minutes = DepartureFormatting.wholeMinutes(until: date, now: now)
        if minutes < 1 { return "due now" }
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}
