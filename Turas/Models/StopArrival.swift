import Foundation

/// A predicted arrival at a stop, computed by the server from the GTFS
/// schedule and GTFS-RT trip updates (or the Luas Forecast API).
struct StopArrival: Identifiable, Equatable, Sendable {
    let id: String              // trip_id for uniqueness
    let routeId: String         // Public route name (e.g. "39A")
    let headsign: String?       // Destination name
    let delay: Int              // Delay in seconds (positive = late)
    let predictedArrival: Date
    let isLive: Bool            // true = a vehicle is reporting for this trip
    let isCancelled: Bool       // true = trip cancelled by operator
    /// Where the time came from, when the server says; nil from a server
    /// that predates the field, and for Luas forecasts.
    var reportedSource: DepartureSource? = nil

    /// What the row shows: the server's source, else live or timetable by
    /// `isLive`.
    var source: DepartureSource { reportedSource ?? (isLive ? .live : .timetable) }
}
