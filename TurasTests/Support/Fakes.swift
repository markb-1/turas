import CoreLocation
import Foundation
@testable import Turas

/// Canned data shared by the model tests.
enum SampleData {
    static let elevenUTC = Date(timeIntervalSince1970: 1_791_630_000) // 2026-10-10T11:00:00Z

    static let collegeGreen = DepartureStop(id: "8220DB000400", name: "College Green", lat: 53.3441, lon: -6.2595, distanceM: 90)
    static let dameStreet = DepartureStop(id: "8220DB000401", name: "Dame Street", lat: 53.3439, lon: -6.2660, distanceM: 420)

    static let abbeyStreet = DepartureStop(id: "LUAS-ABB", name: "Abbey Street", lat: 53.3485, lon: -6.2583, distanceM: 300)
    static let taraStreet = DepartureStop(id: "IR-TARA", name: "Tara Street", lat: 53.3470, lon: -6.2545, distanceM: 350)

    static func time(_ minutes: Int, source: DepartureSource = .live, cancelled: Bool = false) -> DepartureTime {
        DepartureTime(tripId: "trip-\(minutes)", at: elevenUTC.addingTimeInterval(TimeInterval(minutes * 60)),
                      delay: 0, source: source, cancelled: cancelled)
    }

    /// Two bus rows at two stops, or one Luas/train row, all timed from `elevenUTC`.
    static func nearby(mode: TransportMode = .bus) -> NearbyResponse {
        switch mode {
        case .bus:
            return NearbyResponse(stops: [collegeGreen, dameStreet], departures: [
                NearbyDeparture(route: "39A", agencyId: "1", direction: 0, headsign: "Ongar", stopId: collegeGreen.id,
                                distanceM: 90, times: [time(2), time(14, source: .realtime), time(27, source: .timetable)]),
                NearbyDeparture(route: "16", agencyId: "1", direction: 1, headsign: "Ballinteer", stopId: dameStreet.id,
                                distanceM: 420, times: [time(5)]),
            ])
        case .luas:
            return NearbyResponse(stops: [abbeyStreet], departures: [
                NearbyDeparture(route: "Red", agencyId: "10000", direction: 0, headsign: "Tallaght", stopId: abbeyStreet.id,
                                distanceM: 300, times: [time(3), time(9)]),
            ])
        case .train:
            return NearbyResponse(stops: [taraStreet], departures: [
                NearbyDeparture(route: "DART", agencyId: "IR", direction: 1, headsign: "Bray", stopId: taraStreet.id,
                                distanceM: 350, times: [time(6)]),
            ])
        }
    }

    /// What `/stations` lists: two stations per rail mode, none for bus.
    static func stations(mode: TransportMode) -> [Station] {
        switch mode {
        case .bus:
            return []
        case .luas:
            return [Station(id: "LUAS-ABB", name: "Abbey Street", lat: 53.3485, lon: -6.2583),
                    Station(id: "LUAS-JER", name: "Jervis", lat: 53.3478, lon: -6.2665)]
        case .train:
            return [Station(id: "IR-CON", name: "Connolly", lat: 53.3531, lon: -6.2489),
                    Station(id: "IR-TARA", name: "Tara Street", lat: 53.3470, lon: -6.2545)]
        }
    }

    /// What `/departures` answers for the sample stops: every route and
    /// direction at the stop, distance 0, times from `elevenUTC`.
    static func stopDepartures(for stopId: String) -> StopDepartures? {
        switch stopId {
        case collegeGreen.id:
            return StopDepartures(
                stop: StopInfo(id: collegeGreen.id, name: "College Green", code: "400", lat: collegeGreen.lat, lon: collegeGreen.lon, modes: [.bus]),
                departures: [
                    NearbyDeparture(route: "39A", agencyId: "1", direction: 0, headsign: "Ongar", stopId: collegeGreen.id,
                                    distanceM: 0, times: [time(2), time(14, source: .realtime), time(27, source: .timetable)]),
                    NearbyDeparture(route: "46A", agencyId: "1", direction: 0, headsign: "Dún Laoghaire", stopId: collegeGreen.id,
                                    distanceM: 0, times: [time(8, source: .timetable)]),
                ])
        case dameStreet.id:
            return StopDepartures(
                stop: StopInfo(id: dameStreet.id, name: "Dame Street", code: "401", lat: dameStreet.lat, lon: dameStreet.lon, modes: [.bus]),
                departures: [
                    NearbyDeparture(route: "16", agencyId: "1", direction: 1, headsign: "Ballinteer", stopId: dameStreet.id,
                                    distanceM: 0, times: [time(5)]),
                ])
        case abbeyStreet.id:
            return StopDepartures(
                stop: StopInfo(id: abbeyStreet.id, name: "Abbey Street", code: nil, lat: abbeyStreet.lat, lon: abbeyStreet.lon, modes: [.luas]),
                departures: [
                    NearbyDeparture(route: "Red", agencyId: "10000", direction: 0, headsign: "Tallaght", stopId: abbeyStreet.id,
                                    distanceM: 0, times: [time(3), time(9)]),
                    NearbyDeparture(route: "Red", agencyId: "10000", direction: 1, headsign: "The Point", stopId: abbeyStreet.id,
                                    distanceM: 0, times: [time(4), time(11)]),
                ])
        case taraStreet.id:
            return StopDepartures(
                stop: StopInfo(id: taraStreet.id, name: "Tara Street", code: nil, lat: taraStreet.lat, lon: taraStreet.lon, modes: [.train]),
                departures: [
                    NearbyDeparture(route: "DART", agencyId: "IR", direction: 1, headsign: "Bray", stopId: taraStreet.id,
                                    distanceM: 0, times: [time(6)]),
                ])
        default:
            return nil
        }
    }
}

struct NearbyCall: Equatable {
    let lat: Double
    let lon: Double
    let mode: TransportMode
}

/// A scripted NearbySource. With a clock and a delay it sleeps on the test
/// clock before answering, so tests can interleave responses. The sleep is
/// detached, so cancelling the caller does not cut the answer short: tests
/// of the models' generation guards need the late answer to arrive.
actor FakeNearbySource: NearbySource {
    static func wait(_ delay: Duration, on clock: ManualClock) async {
        await Task.detached { try? await clock.sleep(for: delay) }.value
    }

    private let clock: ManualClock?
    private var responses: [TransportMode: NearbyResponse] = [.bus: SampleData.nearby(mode: .bus), .luas: SampleData.nearby(mode: .luas), .train: SampleData.nearby(mode: .train)]
    private var error: Error?
    private var errors: [TransportMode: Error] = [:]
    private var delay: Duration?
    private var isHeld = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var calls: [NearbyCall] = [] {
        didSet { callCountBox.value = calls.count }
    }
    /// `calls.count`, readable without awaiting (for `waitUntil` closures).
    nonisolated var callCount: Int { callCountBox.value }
    private nonisolated let callCountBox = AtomicInt()

    init(clock: ManualClock? = nil) {
        self.clock = clock
    }

    func setResponse(_ response: NearbyResponse, for mode: TransportMode) { responses[mode] = response }
    func setError(_ error: Error?) { self.error = error }
    func setError(_ error: Error?, for mode: TransportMode) { errors[mode] = error }
    func setDelay(_ delay: Duration?) { self.delay = delay }
    /// Holds every call until `release()`.
    func holdNext() { isHeld = true }
    func release() {
        isHeld = false
        held.forEach { $0.resume() }
        held = []
    }

    func fetchNearby(lat: Double, lon: Double, mode: TransportMode) async throws -> NearbyResponse {
        calls.append(NearbyCall(lat: lat, lon: lon, mode: mode))
        if let delay, let clock {
            await Self.wait(delay, on: clock)
        }
        if isHeld { await withCheckedContinuation { held.append($0) } }
        if let error = error ?? errors[mode] { throw error }
        return responses[mode] ?? .empty
    }
}

/// A scripted SearchSource. Each call answers with the response, error and
/// delay scripted when it was made, so with a clock and a delay a test can
/// hold one answer, script and deliver a newer one, then release the held
/// (stale) answer by advancing the clock; `answerCount` shows when it lands.
actor FakeSearchSource: SearchSource {
    struct Query: Equatable {
        let query: String
        let mode: TransportMode?
        var near: CLLocationCoordinate2D? = nil

        static func == (a: Query, b: Query) -> Bool {
            a.query == b.query && a.mode == b.mode
                && a.near?.latitude == b.near?.latitude && a.near?.longitude == b.near?.longitude
        }
    }

    private let clock: ManualClock?
    private var response = SearchResponse.empty
    private var error: Error?
    private var delay: Duration?
    private(set) var queries: [Query] = [] {
        didSet { queryCountBox.value = queries.count }
    }
    /// `queries.count`, readable without awaiting.
    nonisolated var queryCount: Int { queryCountBox.value }
    private nonisolated let queryCountBox = AtomicInt()
    /// Calls that have returned or thrown, readable without awaiting.
    nonisolated var answerCount: Int { answerCountBox.value }
    private nonisolated let answerCountBox = AtomicInt()

    init(clock: ManualClock? = nil) {
        self.clock = clock
    }

    func setResponse(_ response: SearchResponse) { self.response = response }
    func setError(_ error: Error?) { self.error = error }
    func setDelay(_ delay: Duration?) { self.delay = delay }

    func search(query: String, mode: TransportMode?, near: CLLocationCoordinate2D?) async throws -> SearchResponse {
        queries.append(Query(query: query, mode: mode, near: near))
        // Snapshot before suspending: a later setResponse must not change an
        // answer already in flight.
        let (response, error, delay) = (self.response, self.error, self.delay)
        if let delay, let clock {
            await FakeNearbySource.wait(delay, on: clock)
        }
        answerCountBox.value += 1
        if let error { throw error }
        return response
    }
}

/// A scripted FocusSource that counts calls.
actor FakeFocusSource: FocusSource {
    private var vehicles: [Vehicle] = []
    private var arrivals: [StopArrival] = []
    private var luasArrivals: [StopArrival] = []
    private var error: Error?
    private var vehicleError: Error?
    private var holdsVehicles = false
    private var heldVehicles: CheckedContinuation<Void, Never>?
    private(set) var vehicleFetches = 0 {
        didSet { vehicleFetchBox.value = vehicleFetches }
    }
    private(set) var arrivalFetches = 0 {
        didSet { arrivalFetchBox.value = arrivalFetches }
    }
    private(set) var luasFetches = 0 {
        didSet { luasFetchBox.value = luasFetches }
    }
    /// Counts readable without awaiting.
    nonisolated var vehicleFetchCount: Int { vehicleFetchBox.value }
    nonisolated var arrivalFetchCount: Int { arrivalFetchBox.value }
    nonisolated var luasFetchCount: Int { luasFetchBox.value }
    private nonisolated let vehicleFetchBox = AtomicInt()
    private nonisolated let arrivalFetchBox = AtomicInt()
    private nonisolated let luasFetchBox = AtomicInt()
    private(set) var lastArrivalRequest: (stopId: String, route: RouteRef, direction: Int)?

    func setVehicles(_ vehicles: [Vehicle]) { self.vehicles = vehicles }
    func setArrivals(_ arrivals: [StopArrival]) { self.arrivals = arrivals }
    func setLuasArrivals(_ arrivals: [StopArrival]) { self.luasArrivals = arrivals }
    /// Fails every call.
    func setError(_ error: Error?) { self.error = error }
    /// Fails the vehicle calls only.
    func setVehicleError(_ error: Error?) { self.vehicleError = error }
    /// Holds the next vehicle call until `releaseVehicles()`.
    func holdVehicles() { holdsVehicles = true }
    func releaseVehicles() {
        holdsVehicles = false
        heldVehicles?.resume()
        heldVehicles = nil
    }

    func fetchVehicles(mode: TransportMode) async throws -> [Vehicle] {
        vehicleFetches += 1
        if holdsVehicles {
            holdsVehicles = false
            await withCheckedContinuation { heldVehicles = $0 }
        }
        if let error = error ?? vehicleError { throw error }
        return vehicles.filter { $0.mode == mode }
    }

    func fetchArrivals(stopId: String, route: RouteRef, direction: Int) async throws -> [StopArrival] {
        arrivalFetches += 1
        lastArrivalRequest = (stopId, route, direction)
        if let error { throw error }
        return arrivals
    }

    func fetchLuasArrivals(stopId: String, direction: Int, routeName: String) async throws -> [StopArrival] {
        luasFetches += 1
        lastArrivalRequest = (stopId, RouteRef(name: routeName), direction)
        if let error { throw error }
        return luasArrivals
    }
}

/// A scripted StopSource: the SampleData answer for a stop, 404 for an
/// unknown stop, or the scripted error. Counts calls by stop ID.
///
/// To test a stale answer, hold a stop's answer back: `hold(stopId)` makes
/// the next `fetchDepartures` for that stop record its call, then suspend
/// (with its answer already decided) until `release(stopId)`. Wait for
/// `callCount` to include the held call, switch stops, then release and
/// wait for `answerCount`. Without `hold` every call answers immediately.
actor FakeStopSource: StopSource {
    private var responses: [String: StopDepartures] = Dictionary(uniqueKeysWithValues:
        [SampleData.collegeGreen, SampleData.dameStreet, SampleData.abbeyStreet, SampleData.taraStreet].compactMap { stop in
            SampleData.stopDepartures(for: stop.id).map { (stop.id, $0) }
        })
    private var error: Error?
    private var errors: [String: Error] = [:]
    private var held: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    private(set) var stopIds: [String] = [] {
        didSet { callCountBox.value = stopIds.count }
    }
    /// `stopIds.count`, readable without awaiting.
    nonisolated var callCount: Int { callCountBox.value }
    private nonisolated let callCountBox = AtomicInt()
    /// Calls that have returned or thrown, readable without awaiting.
    nonisolated var answerCount: Int { answerCountBox.value }
    private nonisolated let answerCountBox = AtomicInt()

    func setResponse(_ response: StopDepartures?, for stopId: String) { responses[stopId] = response }
    func setError(_ error: Error?) { self.error = error }
    /// Fails the calls for one stop only.
    func setError(_ error: Error?, for stopId: String) { errors[stopId] = error }

    /// Holds the next call for `stopId` until `release(_:)`. One call only.
    func hold(_ stopId: String) { held.insert(stopId) }

    /// Lets the held call(s) for `stopId` return the answer they decided on.
    /// Before the call is made, it cancels the hold instead.
    func release(_ stopId: String) {
        held.remove(stopId)
        for continuation in waiting.removeValue(forKey: stopId) ?? [] { continuation.resume() }
    }

    /// Several stops are recorded, answered and held as one key, "A,B,C".
    func fetchDepartures(stopIds ids: [String]) async throws -> StopDepartures {
        let stopId = ids.joined(separator: ",")
        stopIds.append(stopId)
        // Decide the answer before holding: a later setResponse must not
        // change an answer already in flight.
        let (response, error) = (responses[stopId], self.error ?? errors[stopId])
        if held.remove(stopId) != nil {
            await withCheckedContinuation { waiting[stopId, default: []].append($0) }
        }
        answerCountBox.value += 1
        if let error { throw error }
        guard let response else { throw TurasServerError.httpError(statusCode: 404) }
        return response
    }
}

/// A scripted StationSource: SampleData's stations per rail mode, 400 for
/// bus (as the server), or the scripted error. Counts calls by mode.
actor FakeStationSource: StationSource {
    private var stations: [TransportMode: [Station]] = [.luas: SampleData.stations(mode: .luas), .train: SampleData.stations(mode: .train)]
    private var error: Error?
    private(set) var modes: [TransportMode] = [] {
        didSet { callCountBox.value = modes.count }
    }
    /// `modes.count`, readable without awaiting.
    nonisolated var callCount: Int { callCountBox.value }
    private nonisolated let callCountBox = AtomicInt()

    func setStations(_ stations: [Station], for mode: TransportMode) { self.stations[mode] = stations }
    func setError(_ error: Error?) { self.error = error }

    func fetchStations(mode: TransportMode) async throws -> [Station] {
        modes.append(mode)
        if let error { throw error }
        guard mode != .bus else { throw TurasServerError.httpError(statusCode: 400) }
        return stations[mode] ?? []
    }
}

/// A lock-protected counter the fakes expose for synchronous reads, so a
/// `waitUntil` closure can watch a call count without awaiting the actor.
final class AtomicInt: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0

    var value: Int {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// A scripted RideSource: an answer per leg, keyed "route|from|to", else an
/// empty served leg; or the scripted error. Records each query in order.
actor FakeRideSource: RideSource {
    private var responses: [String: RidesResponse] = [:]
    private var errors: [String: Error] = [:]
    private var error: Error?
    private(set) var queries: [String] = [] {
        didSet { callCountBox.value = queries.count }
    }
    /// `queries.count`, readable without awaiting.
    nonisolated var callCount: Int { callCountBox.value }
    private nonisolated let callCountBox = AtomicInt()

    static func key(route: String, from: String, to: String) -> String { "\(route)|\(from)|\(to)" }

    func setResponse(_ response: RidesResponse, route: String, from: String, to: String) {
        responses[Self.key(route: route, from: from, to: to)] = response
    }

    func setError(_ error: Error?) { self.error = error }
    func setError(_ error: Error?, route: String, from: String, to: String) { errors[Self.key(route: route, from: from, to: to)] = error }

    func fetchRides(route: RouteRef, direction: Int, from: String, to: String) async throws -> RidesResponse {
        let key = Self.key(route: route.name, from: from, to: to)
        queries.append(key)
        if let error = error ?? errors[key] { throw error }
        return responses[key] ?? RidesResponse(from: RideStop(id: from, name: from), to: RideStop(id: to, name: to), mode: .bus, rides: [])
    }
}
