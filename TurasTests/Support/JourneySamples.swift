import Foundation
@testable import Turas

/// The spec's example journey to St. Stephen's Green: way A, the 14 from Ballinteer
/// Pk to Dundrum Luas then the Green Line from Dundrum; way B, the 116 to
/// Balally Drive then the Green Line from Balally.
enum JourneySamples {
    static let ballinteer = SavedPlace(id: "8250DB002859", name: "Ballinteer Pk", lat: 53.2771, lon: -6.2541)
    static let dundrumBus = SavedPlace(id: "8250DB002825", name: "Dundrum Luas", lat: 53.2927, lon: -6.2441)
    static let dundrum = SavedPlace(id: "8250GA00286", name: "Dundrum", lat: 53.2924, lon: -6.2451)
    static let balallyBus = SavedPlace(id: "8250DB004950", name: "Balally Drive", lat: 53.2853, lon: -6.2403)
    static let balally = SavedPlace(id: "8250GA00288", name: "Balally", lat: 53.2861, lon: -6.2367)
    static let stephensGreen = SavedPlace(id: "8220GA00282", name: "St. Stephen's Green", lat: 53.3391, lon: -6.2612)

    static let fourteen = Journey.Leg(route: RouteRef(name: "14", agencyId: "1"), mode: .bus, direction: 0,
                                      destinations: ["Dundrum Luas"], from: ballinteer, to: dundrumBus)
    static let greenFromDundrum = Journey.Leg(route: RouteRef(name: "Green", agencyId: "10000"), mode: .luas, direction: 1,
                                              destinations: ["Broombridge", "Parnell"], from: dundrum, to: stephensGreen)
    static let oneSixteen = Journey.Leg(route: RouteRef(name: "116", agencyId: "1"), mode: .bus, direction: 1,
                                        destinations: ["Parnell Sq"], from: ballinteer, to: balallyBus)
    static let greenFromBalally = Journey.Leg(route: RouteRef(name: "Green", agencyId: "10000"), mode: .luas, direction: 1,
                                              destinations: ["Broombridge", "Parnell"], from: balally, to: stephensGreen)

    static let viaDundrum = Journey.Way(id: "A", legs: [fourteen, greenFromDundrum], walks: [120], walkToStart: 180)
    static let viaBalally = Journey.Way(id: "B", legs: [oneSixteen, greenFromBalally], walks: [240], walkToStart: 180)
    static let toStephensGreen = Journey(id: "J", name: "To St. Stephen's Green", ways: [viaDundrum, viaBalally])

    static func ride(_ trip: String, departIn depart: Double, arriveIn arrive: Double, now: Date,
                     source: DepartureSource = .live, arriveSource: DepartureSource? = nil, basis: Ride.Basis = .trip,
                     untracked: Bool = false, cancelled: Bool = false) -> Ride {
        Ride(tripId: trip, cancelled: cancelled, untracked: untracked,
             depart: Ride.Departure(at: now.addingTimeInterval(depart * 60), source: source),
             arrive: Ride.Arrival(at: now.addingTimeInterval(arrive * 60), source: arriveSource ?? source, basis: basis))
    }

    static func response(_ leg: Journey.Leg, _ rides: [Ride], served: Bool = true, next: Date? = nil) -> RidesResponse {
        RidesResponse(from: RideStop(id: leg.from.id, name: leg.from.name), to: RideStop(id: leg.to.id, name: leg.to.name),
                      mode: leg.mode, served: served, rides: rides, nextDeparture: next)
    }
}
