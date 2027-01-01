import Combine
import CoreLocation
import Foundation
import MapKit
import SwiftUI
import UIKit

/// The home screen: which panel is showing, the mode, the map camera and
/// the user's location. Rows, search results, the stop view and route
/// focus live in the child models; this one wires the transitions.
///
/// The timeline follows the map: the view reports where the camera
/// settled and `NearbyModel` fetches for it. Opening the stop view or
/// route focus pauses the timeline and saves the camera; closing the
/// last of them puts the camera back on the place the rows were fetched
/// for, so the rows and scroll position stay intact and the resumed
/// fetch matches the map. Focus opened from the stop view returns to it.
@MainActor
final class HomeModel: ObservableObject {
    enum Screen: Equatable {
        case timeline
        case search
        case stop(StopTarget)
        case focus(RouteFocusTarget)
        /// A saved journey's next connections (by journey ID).
        case journey(String)
    }

    enum LocationState: Equatable {
        /// Authorisation not determined: the priming card is showing.
        case undecided
        /// Following the user's location.
        case located
        /// Not now, denied or restricted: the map started at O'Connell Bridge.
        case cityCentre
        /// Authorisation was taken away while running; the map stays put.
        case off
    }

    /// A pin as the map draws it.
    struct MapPin: Identifiable, Equatable {
        let target: StopTarget
        let isHighlighted: Bool
        /// A saved stop: the pin carries a star.
        var isSaved = false

        var id: String { target.id }
    }

    typealias FocusFactory = @MainActor (RouteFocusTarget, CLLocationCoordinate2D, CLLocationCoordinate2D?) -> RouteFocusModel
    /// Makes the stop view's model for a stop and the user's location
    /// (nil without authorisation).
    typealias StopFactory = @MainActor (StopTarget, CLLocationCoordinate2D?) -> StopModel
    /// Makes the journey view's map model.
    typealias JourneyFactory = @MainActor (Journey) -> JourneyModel
    /// Makes "Then…"'s model from route focus's first leg and its stops after the open one.
    typealias BuilderFactory = @MainActor (JourneyBuilderModel.PendingLeg, [RouteStop]) -> JourneyBuilderModel
    /// Re-fetches stale route lists (StaticDataStore.refreshRoutesIfStale).
    typealias RouteRefresh = @Sendable () async -> Void

    /// O'Connell Bridge.
    static let cityCentre = CLLocationCoordinate2D(latitude: 53.3472, longitude: -6.2592)
    static let homeSpan = MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)

    /// The timeline's zoom for a mode: its circle (300 m bus, 800 m Luas and
    /// train) fits below the search field.
    static func span(for mode: TransportMode) -> MKCoordinateSpan {
        mode == .bus ? homeSpan : MKCoordinateSpan(latitudeDelta: 0.024, longitudeDelta: 0.024)
    }

    @Published private(set) var screen: Screen = .timeline {
        didSet {
            if screen != oldValue { clearSaveNote() }
        }
    }
    /// The tab: Saved, or the timeline of `mode`.
    @Published private(set) var tab: HomeTab
    /// The timeline's mode: the tab's, or on Saved the last one shown (search
    /// puts its results first).
    @Published private(set) var mode: TransportMode = .bus
    @Published var cameraPosition: MapCameraPosition = .region(MKCoordinateRegion(center: HomeModel.cityCentre, span: HomeModel.homeSpan)) {
        didSet {
            // MapKit clears the region on the user's first pan or zoom.
            if cameraPosition.region == nil, oldValue.region != nil { userMovedMap() }
        }
    }
    @Published private(set) var locationState: LocationState = .undecided
    /// Where the camera last settled.
    @Published private(set) var centre: CLLocationCoordinate2D = HomeModel.cityCentre
    @Published private(set) var focus: RouteFocusModel?
    /// The stop view's model. It stays while route focus is open over the
    /// stop view, which is how closing focus knows to return there.
    @Published private(set) var stop: StopModel?
    /// The journey view's map. It stays while route focus is open over the
    /// journey view, which is how closing focus knows to return there.
    @Published private(set) var journey: JourneyModel?
    /// The journey view's journey. It stays while route focus is open over it.
    @Published private(set) var journeyId: String?
    /// "Then…" while it is open over route focus.
    @Published private(set) var builder: JourneyBuilderModel?

    let nearby: NearbyModel
    let search: SearchModel
    let stations: StationStore
    let saved: SavedModel
    var favourites: FavouritesStore { saved.store }

    /// What a star just did, shown with Undo for a few seconds.
    struct SaveNote: Equatable {
        enum Item { case stop, route, journey }
        let item: Item
        /// Saved, or taken away.
        let isSaved: Bool

        var text: String { isSaved ? "Saved" : "Removed" }
    }

    /// How long "Saved · Undo" stays.
    nonisolated static let saveNoteDuration: Duration = .seconds(4)
    private let saveNoteDuration: Duration
    @Published private(set) var saveNote: SaveNote?
    private var undoSave: (() -> Void)?
    private var saveNoteTask: Task<Void, Never>?

    private let clock: AppClock
    /// Tells VoiceOver something (a star's "Saved").
    private let announce: @MainActor (String) -> Void
    /// While VoiceOver runs the note stays until the screen changes: a timed
    /// Undo is gone before a VoiceOver user reaches it.
    private let isVoiceOverRunning: @MainActor () -> Bool
    private let location: LocationProviding
    private let makeFocus: FocusFactory
    private let makeStop: StopFactory
    private let makeJourney: JourneyFactory?
    private let makeBuilder: BuilderFactory?
    /// Where the journey view's camera goes back to from route focus.
    private var journeyRegion: MKCoordinateRegion?
    private var journeyCancellable: AnyCancellable?
    private var builderCancellable: AnyCancellable?
    private let refreshRoutes: RouteRefresh?
    private var routeRefreshTask: Task<Void, Never>?
    /// The span the camera last settled at, when the view reports it. Once
    /// the user moves the map, `cameraPosition` no longer holds a region.
    private var settledSpan: MKCoordinateSpan?
    /// Where closing the stop view or route focus puts the camera.
    private var timelineRegion: MKCoordinateRegion?
    /// Times the user has moved the map, on any screen. Compared with the
    /// count when something slow began: a move made since wins over it.
    private var mapMoves = 0
    /// `mapMoves` when the route screen last asked for its own camera (opening
    /// it or ⇄): a move since then wins over its framing.
    private var focusMoves = 0
    /// Times the user has chosen the timeline's place: a pan or zoom of it,
    /// or a place result.
    private var timelineChoices = 0
    private var hasAppeared = false
    private var isLocating = false
    private var cancellables: Set<AnyCancellable> = []
    private var focusCancellable: AnyCancellable?
    private var stopCancellable: AnyCancellable?

    init(
        nearby: NearbyModel,
        search: SearchModel,
        stations: StationStore,
        saved: SavedModel,
        location: LocationProviding,
        clock: AppClock = .system,
        announce: @escaping @MainActor (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) },
        isVoiceOverRunning: @escaping @MainActor () -> Bool = { UIAccessibility.isVoiceOverRunning },
        saveNoteDuration: Duration = HomeModel.saveNoteDuration,
        refreshRoutes: RouteRefresh? = nil,
        makeFocus: @escaping FocusFactory,
        makeStop: @escaping StopFactory,
        makeJourney: JourneyFactory? = nil,
        makeBuilder: BuilderFactory? = nil
    ) {
        self.nearby = nearby
        self.search = search
        self.stations = stations
        self.saved = saved
        self.clock = clock
        self.announce = announce
        self.isVoiceOverRunning = isVoiceOverRunning
        self.saveNoteDuration = saveNoteDuration
        self.location = location
        self.makeFocus = makeFocus
        self.makeStop = makeStop
        self.makeJourney = makeJourney
        self.makeBuilder = makeBuilder
        self.refreshRoutes = refreshRoutes
        self.tab = saved.store.lastTab
        // Views observe this model; forward the children's changes.
        nearby.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        search.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        stations.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        saved.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        // The app reopens on the last tab used.
        if let mode = tab.mode {
            self.mode = mode
            nearby.setMode(mode)
            search.setMode(mode)
            cameraPosition = .region(MKCoordinateRegion(center: Self.cityCentre, span: Self.span(for: mode)))
        } else {
            nearby.pause() // the timeline waits until a mode tab shows
        }
        location.authorizationStatusPublisher
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] status in self?.authorizationChanged(to: status) }
            .store(in: &cancellables)
        // The stop view's distance and route focus's walking time follow new
        // fixes and authorisation. The publishers fire before the properties change, so use their values.
        location.userLocationPublisher
            .combineLatest(location.authorizationStatusPublisher)
            .sink { [weak self] coordinate, status in
                let usable = Self.isAuthorised(status) ? coordinate : nil
                self?.stop?.userLocation = usable
                self?.focus?.userLocation = usable
                self?.saved.userLocation = usable
            }
            .store(in: &cancellables)
    }

    /// Only while iOS has not been asked: an authorised user waiting for
    /// the first fix never sees it.
    var showsPrimingCard: Bool {
        locationState == .undecided && location.authorizationStatus == .notDetermined && screen == .timeline
    }

    /// "Showing city centre" explains the timeline's place, so Saved (which
    /// does not follow the map) leaves it out. "Location is off" stays: the
    /// saved rows' distances need it.
    var locationNote: String? {
        switch locationState {
        case .cityCentre: return isAtCityCentre && tab != .saved ? "Showing city centre" : nil
        case .off: return "Location is off"
        case .undecided, .located: return nil
        }
    }

    private var isAtCityCentre: Bool {
        NearbyModel.distance(centre, Self.cityCentre) < TransportMode.bus.nearbyRadiusMetres
    }

    /// Whether the near-me button can do anything (when undecided, it
    /// shows the iOS prompt).
    var canLocate: Bool {
        switch location.authorizationStatus {
        case .notDetermined, .authorizedWhenInUse, .authorizedAlways: return true
        default: return false
        }
    }

    var userLocation: CLLocationCoordinate2D? { location.userLocation }

    /// The user's location while authorised: a fix from before location
    /// was turned off is no longer where the user is.
    private var authorisedUserLocation: CLLocationCoordinate2D? {
        Self.isAuthorised(location.authorizationStatus) ? location.userLocation : nil
    }

    nonisolated private static func isAuthorised(_ status: CLAuthorizationStatus) -> Bool {
        status == .authorizedWhenInUse || status == .authorizedAlways
    }

    /// A route-list refresh is running.
    var isRefreshingRoutes: Bool { routeRefreshTask != nil }

    /// The pins for the current mode: every bus stop `/nearby` returned
    /// (within 300 m of the centre), or every station of the mode once
    /// `/stations` has answered, with `/nearby`'s stops until then.
    var pins: [StopTarget] {
        if tab == .saved {
            return favourites.saved.stops.map(\.target)
        }
        if mode != .bus, let stations = stations.stations(for: mode) {
            return stations.map { StopTarget($0, mode: mode) }
        }
        return nearby.stops.map { StopTarget($0, mode: mode) }
    }

    /// The pins to draw: `pins`, with the stop view's stop highlighted and
    /// added when it is not among them (a stop result can lie outside the
    /// pins fetched for the timeline's place).
    var mapPins: [MapPin] {
        let pins = pins
        let savedIds = Set(favourites.saved.stops.map(\.id))
        func pin(_ target: StopTarget, highlighted: Bool) -> MapPin {
            MapPin(target: target, isHighlighted: highlighted, isSaved: savedIds.contains(SavedStop(target).id))
        }
        guard case .stop(let target) = screen else {
            return pins.map { pin($0, highlighted: false) }
        }
        var drawn = pins.map { pin($0, highlighted: $0.id == target.id) }
        if !pins.contains(where: { $0.id == target.id }) {
            drawn.append(pin(target, highlighted: true))
        }
        return drawn
    }

    /// The centre marker and the mode's circle: the timeline's place. Saved
    /// has no place; the map stays where it is.
    var showsCentreMarker: Bool {
        tab != .saved && (screen == .timeline || screen == .search)
    }

    // MARK: - Lifecycle

    func onAppear() {
        guard !hasAppeared else { return }
        hasAppeared = true
        refreshRouteListsIfStale()
        if tab == .saved {
            saved.show()
        } else {
            stations.load(mode)
        }
        switch location.authorizationStatus {
        case .notDetermined:
            locationState = .undecided
        case .authorizedWhenInUse, .authorizedAlways:
            // A recent fix shows the right streets while the new one comes.
            if let recent = location.userLocation {
                locationState = .located
                cameraPosition = .region(MKCoordinateRegion(center: recent, span: Self.homeSpan))
            }
            locateMovingMap()
        default:
            locationState = .cityCentre
        }
    }

    func scenePhaseChanged(to phase: ScenePhase) {
        if phase == .active {
            refreshRouteListsIfStale()
            refreshLocation()
        }
        focus?.scenePhaseChanged(to: phase)
        stop?.scenePhaseChanged(to: phase)
        journey?.scenePhaseChanged(to: phase)
        switch screen {
        case .focus, .stop:
            return // The timeline stays paused under them.
        case .journey:
            saved.scenePhaseChanged(to: phase) // the journey's times
        case .timeline, .search:
            if tab == .saved {
                saved.scenePhaseChanged(to: phase)
            } else {
                nearby.scenePhaseChanged(to: phase)
            }
        }
    }

    /// Route lists older than 7 days are re-fetched at launch and when the
    /// app comes back, one refresh at a time.
    private func refreshRouteListsIfStale() {
        guard let refreshRoutes, routeRefreshTask == nil else { return }
        routeRefreshTask = Task { [weak self] in
            await refreshRoutes()
            self?.routeRefreshTask = nil
        }
    }

    /// The map camera started to move. With no region in the position it is
    /// the user: the model always sets one. (The position does not change
    /// again for a second pan.)
    func mapStartedMoving() {
        if cameraPosition.region == nil { userMovedMap() }
    }

    private func userMovedMap() {
        mapMoves += 1
        if screen == .timeline || screen == .search {
            timelineChoices += 1
        }
    }

    /// The map camera stopped moving. In route focus the camera follows the
    /// route, and in the stop view the stop, so the timeline is left alone.
    func mapCameraSettled(centre: CLLocationCoordinate2D, span: MKCoordinateSpan? = nil) {
        self.centre = centre
        if case .focus = screen { return }
        if case .journey = screen { return }
        if let span {
            settledSpan = span
        }
        if case .stop = screen { return }
        search.near = centre
        if tab == .saved {
            nearby.returnPlaceChanged(to: centre) // fetched when a mode tab shows
        } else {
            nearby.cameraSettled(at: centre)
        }
    }

    // MARK: - Location

    /// "Allow location" on the priming card: shows the iOS prompt.
    func allowLocation() {
        locateMovingMap()
    }

    /// "Not now" on the priming card.
    func notNow() {
        locationState = .cityCentre
        cameraPosition = .region(MKCoordinateRegion(center: Self.cityCentre, span: Self.homeSpan))
    }

    /// The near-me button: back to the user's location (asking first if
    /// authorisation is still undecided).
    func goNearMe() {
        locateMovingMap()
    }

    /// Back in the foreground: a fresh fix for the stop view's distance and
    /// route focus's walking time. Never prompts, and the map stays put.
    private func refreshLocation() {
        guard Self.isAuthorised(location.authorizationStatus), !isLocating else { return }
        Task { await locate(movingMapIfChoicesAre: nil) }
    }

    /// Asks for a fix and moves the timeline there, unless the user chooses
    /// another place from now until it lands.
    private func locateMovingMap() {
        let choices = timelineChoices
        Task { await locate(movingMapIfChoicesAre: choices) }
    }

    /// Puts the timeline at `coordinate`. Under a stop or route the map stays
    /// on it, and this is where back goes.
    private func moveTimeline(to coordinate: CLLocationCoordinate2D) {
        let region = MKCoordinateRegion(center: coordinate, span: Self.homeSpan)
        if timelineRegion != nil {
            timelineRegion = region
            nearby.returnPlaceChanged(to: coordinate)
        } else {
            cameraPosition = .region(region)
        }
    }

    /// Asks for a fix, moving the timeline to it only if `timelineChoices` is
    /// still `choices` (nil: never). Without a fix, a first answer falls back
    /// to the city centre if the user has not chosen a place; any other state
    /// keeps the map where it is.
    private func locate(movingMapIfChoicesAre choices: Int?) async {
        isLocating = true
        defer { isLocating = false }
        let wasUndecided = locationState == .undecided
        if let coordinate = await location.requestLocation() {
            locationState = .located
            if choices == timelineChoices {
                moveTimeline(to: coordinate)
            }
        } else if wasUndecided || locationState == .undecided {
            locationState = .cityCentre
            if timelineChoices == 0 {
                moveTimeline(to: Self.cityCentre)
            }
        }
    }

    /// Settings changes and "Allow Once" expiring arrive here while the app
    /// runs. The map never jumps: the timeline keeps following it.
    private func authorizationChanged(to status: CLAuthorizationStatus) {
        objectWillChange.send() // canLocate and showsPrimingCard read the status
        switch status {
        case .denied, .restricted:
            locationState = locationState == .undecided ? .cityCentre : .off
        case .notDetermined:
            if locationState == .located {
                locationState = .off
            }
        case .authorizedWhenInUse, .authorizedAlways:
            // Turned back on in Settings: refresh the fix, leave the map.
            // (A prompt answered from allowLocation or goNearMe is handled there.)
            if (locationState == .off || locationState == .cityCentre), !isLocating {
                Task { await locate(movingMapIfChoicesAre: nil) }
            }
        @unknown default:
            break
        }
    }

    // MARK: - Tabs

    /// A tab: Saved pauses the timeline and polls the saved items; a mode
    /// tab the reverse. Remembered for the next launch.
    func selectTab(_ tab: HomeTab) {
        guard tab != self.tab else { return }
        let wasSaved = self.tab == .saved
        self.tab = tab
        favourites.lastTab = tab
        let isShowing = screen == .timeline || screen == .search
        guard let mode = tab.mode else {
            nearby.pause()
            if isShowing { saved.show() }
            return
        }
        if wasSaved {
            saved.hide()
            if isShowing { nearby.resume() }
        }
        switchMode(to: mode)
    }

    func selectMode(_ mode: TransportMode) {
        selectTab(HomeTab(mode))
    }

    private func switchMode(to mode: TransportMode) {
        guard mode != self.mode else { return }
        let old = self.mode
        self.mode = mode
        nearby.setMode(mode)
        search.setMode(mode)
        stations.load(mode)
        zoomForCircle(of: mode, after: old)
    }

    /// A tab whose circle the map is too close to show zooms out to it; a
    /// zoom still at the last tab's own moves to the new tab's (so bus comes
    /// back in). A zoom the user chose that shows the circle stays. The
    /// centre stays, so the timeline does not fetch again for the move.
    private func zoomForCircle(of mode: TransportMode, after old: TransportMode) {
        guard screen == .timeline || screen == .search else { return }
        let shown = (settledSpan ?? cameraPosition.region?.span ?? Self.homeSpan).latitudeDelta
        let wanted = Self.span(for: mode)
        let oldSpan = Self.span(for: old).latitudeDelta
        let isOldTabsZoom = abs(shown - oldSpan) < oldSpan * 0.1
        guard shown < wanted.latitudeDelta * 0.9 || isOldTabsZoom else { return }
        cameraPosition = .region(MKCoordinateRegion(center: centre, span: wanted))
    }

    // MARK: - Search

    /// The search field took focus. It shows in every state, so from route
    /// focus or the stop view the timeline comes back first and search
    /// opens over it.
    func beginSearch() {
        if case .search = screen { return }
        if case .focus = screen {
            closeFocus() // lands on the stop view or journey when focus came from it
        }
        if case .stop = screen {
            closeStop()
        }
        if case .journey = screen {
            closeJourney()
        }
        screen = .search
    }

    func cancelSearch() {
        search.clear()
        if screen == .search {
            screen = .timeline
        }
    }

    /// A stop result: the stop view for that stop, as the stop's mode.
    func selectStopResult(_ stop: StopSearchResult) {
        openStop(StopTarget(stop, preferring: mode), span: Self.homeSpan)
    }

    func selectPlaceResult(_ place: PlaceResult) {
        fly(to: place.coordinate)
    }

    /// A route that goes to the searched place: focus in the direction that
    /// heads there, at the stop near the map centre the server chose, listing
    /// only the trips that get there.
    func selectRouteThereResult(_ result: RouteThereResult) {
        search.clear()
        let from = FocusStop(id: result.from.id, name: result.from.name, lat: result.from.lat, lon: result.from.lon)
        var target = RouteFocusTarget(route: result.ref, mode: result.mode, direction: result.direction, headsign: result.headsign, stop: from)
        target.destinations = result.headsigns
        openFocus(target, centre: centre)
    }

    /// A route result: focus, outbound, at the stop nearest the map centre.
    func selectRouteResult(_ route: RouteSearchResult) {
        search.clear()
        openFocus(RouteFocusTarget(route: route.ref, mode: route.mode, direction: 0, headsign: route.headsign(for: 0), stop: nil), centre: centre)
    }

    /// A dot standing for several stops: zoom in until they come apart. The
    /// user chose this place, so a late fix leaves it be.
    func spread(_ group: MapLayout.PinGroup) {
        userMovedMap()
        cameraPosition = .region(MapLayout.region(spreading: group))
    }

    private func fly(to coordinate: CLLocationCoordinate2D) {
        search.clear()
        screen = .timeline
        timelineChoices += 1
        cameraPosition = .region(MKCoordinateRegion(center: coordinate, span: Self.homeSpan))
    }

    // MARK: - Stop view

    /// A pin or a stop result: the stop view, centred on the stop at the
    /// user's zoom (or `span`). From the stop view, another stop replaces
    /// it; the same stop (ID and mode: search and pins can differ in name
    /// and coordinates) is a no-op.
    func openStop(_ target: StopTarget, span: MKCoordinateSpan? = nil) {
        if journeyId != nil {
            // Not reachable from the journey view's map; keeps the state machine total.
            closeJourney()
        }
        if case .search = screen {
            search.clear()
        }
        let isTimelinePaused = focus != nil || stop != nil
        if focus != nil {
            // Not reachable from the map in focus; keeps the state machine
            // total. Over a stop view, close focus as back does (the same
            // stop is then a no-op, another replaces it); over the timeline,
            // the timeline stays paused with its camera saved.
            if stop != nil {
                closeFocus()
            } else {
                endFocus()
            }
        }
        if let stop {
            guard stop.target.id != target.id || stop.target.mode != target.mode else { return }
            clearSaveNote()
            // Replacing a stop: the saved timeline camera still stands.
            stop.stop()
            stopCancellable = nil
        } else if !isTimelinePaused {
            leaveTimeline()
        }
        let model = makeStop(target, authorisedUserLocation)
        stopCancellable = model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        stop = model
        screen = .stop(target)
        cameraPosition = .region(MKCoordinateRegion(center: target.coordinate, span: span ?? settledSpan ?? Self.homeSpan))
        Task { await model.start() }
    }

    /// Back chevron or swipe down on the stop view: the timeline, as it was.
    /// Focus open over the stop view closes with it.
    func closeStop() {
        guard let stop else { return }
        endFocus()
        stop.stop()
        stopCancellable = nil
        self.stop = nil
        returnToTimeline()
    }

    // MARK: - Route focus

    /// A timeline or stop view row: focus on its route, direction and stop.
    func openFocus(departure: NearbyDeparture) {
        let trips = Set(departure.times.map(\.tripId))
        if let stop {
            let target = RouteFocusTarget(route: departure.routeRef, mode: stop.target.mode, direction: departure.direction,
                                          headsign: departure.headsign, stop: stop.focusStop(for: departure), rowTrips: trips)
            openFocus(target, centre: stop.target.coordinate)
        } else {
            let focusStop = nearby.result?.stop(withId: departure.stopId).map(FocusStop.init)
            openFocus(RouteFocusTarget(route: departure.routeRef, mode: mode, direction: departure.direction,
                                       headsign: departure.headsign, stop: focusStop, rowTrips: trips), centre: centre)
        }
    }

    private func openFocus(_ target: RouteFocusTarget, centre focusCentre: CLLocationCoordinate2D) {
        endBuilder()
        if let focus {
            // Replacing a focus: whatever is saved beneath it still stands.
            focus.stop()
        } else if let stop {
            // Focus over the stop view: the stop waits, the timeline is already paused.
            stop.pause()
        } else if journeyId != nil {
            // Focus over the journey view: its times wait, its camera is kept.
            saved.hide()
            journey?.pause()
        } else {
            leaveTimeline()
        }
        let model = makeFocus(target, focusCentre, authorisedUserLocation)
        focusCancellable = model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        focus = model
        screen = .focus(target)
        focusMoves = mapMoves
        model.onRegion = { [weak self, weak model] region in
            guard let self, let model, self.focus === model, self.mapMoves == self.focusMoves else { return }
            self.cameraPosition = .region(region)
        }
        Task { await model.start() }
    }

    /// ⇄ on the route screen: the other direction, framed afresh unless the
    /// user moves the map while it loads.
    func flipFocus() async {
        guard let focus else { return }
        focusMoves = mapMoves
        await focus.flipDirection()
    }

    /// Back chevron or swipe down: the stop view when focus came from it,
    /// else the timeline, as it was.
    func closeFocus() {
        guard focus != nil else { return }
        endFocus()
        if let stop {
            screen = .stop(stop.target)
            cameraPosition = .region(MKCoordinateRegion(center: stop.target.coordinate, span: settledSpan ?? Self.homeSpan))
            stop.resume()
            return
        }
        if let journeyId {
            screen = .journey(journeyId)
            if let journeyRegion { cameraPosition = .region(journeyRegion) }
            saved.show()
            journey?.resume()
            return
        }
        returnToTimeline()
    }

    private func endFocus() {
        endBuilder()
        focus?.stop()
        focusCancellable = nil
        focus = nil
    }

    // MARK: - Journeys

    /// The journey shown, as saved now (an edit shows at once); nil when
    /// none is open or it was deleted.
    var openJourney: Journey? {
        journeyId.flatMap(favourites.journey(id:))
    }

    /// A journey card: its next connections, the Saved tab's times polling
    /// on beneath, the map framing its legs.
    func openJourney(_ journey: Journey) {
        guard screen == .timeline, tab == .saved, journeyId == nil else { return }
        let span = settledSpan ?? cameraPosition.region?.span ?? Self.homeSpan
        timelineRegion = MKCoordinateRegion(center: centre, span: span)
        journeyId = journey.id
        screen = .journey(journey.id)
        guard let makeJourney else { return }
        let model = makeJourney(journey)
        journeyCancellable = model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        self.journey = model
        focusMoves = mapMoves
        model.onRegion = { [weak self, weak model] region in
            guard let self, let model, self.journey === model else { return }
            self.journeyRegion = region
            if self.mapMoves == self.focusMoves, case .journey = self.screen {
                self.cameraPosition = .region(region)
            }
        }
        Task { await model.start() }
    }

    /// Back from the journey view (and route focus over it): Saved, as it was.
    func closeJourney() {
        guard journeyId != nil else { return }
        endFocus()
        journey?.stop()
        journey = nil
        journeyId = nil
        journeyCancellable = nil
        journeyRegion = nil
        returnToTimeline()
    }

    /// The journey view's Edit, done: saved, and drawn as it is now. With
    /// no way left the journey goes, and the view with it.
    func updateOpenJourney(_ edited: Journey) {
        guard edited.id == journeyId else { return }
        guard !edited.ways.isEmpty else { return deleteOpenJourney() }
        favourites.update(edited)
        if let journey {
            Task { await journey.update(edited) }
        }
    }

    /// The journey view's Edit: delete the journey and go back to Saved.
    func deleteOpenJourney() {
        guard let journey = openJourney else { return }
        closeJourney()
        favourites.remove(journey)
    }

    /// Leg 1's trips of the connections the journey view shows (its map's vehicles).
    func plannedFirstTrips(_ journey: Journey) -> Set<String> {
        let plan = saved.plan(journey, now: saved.now())
        return Set(plan.rows(perWay: JourneyView.connectionsPerWay).compactMap { $0.rides.first?.tripId })
    }

    /// A leg in the journey view: route focus for it, back returning to the journey.
    func openJourneyLeg(_ leg: Journey.Leg) {
        guard case .journey = screen else { return }
        openFocus(leg.focusTarget, centre: leg.from.coordinate)
    }

    // MARK: - Then…

    /// "Then…" in route focus: start a journey from its route and stop.
    func beginJourneyBuilder() {
        guard let focus, let start = focus.journeyStart, let makeBuilder else { return }
        let model = makeBuilder(start, focus.stopsAfterHighlighted)
        builderCancellable = model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        builder = model
    }

    /// The builder closed without saving.
    func endBuilder() {
        builder = nil
        builderCancellable = nil
    }

    /// Saves what the builder chose and says so, with Undo.
    func saveJourney() {
        guard let builder else { return }
        let before = favourites.saved.journeys
        guard let journey = builder.save() else { return }
        endBuilder()
        let store = favourites
        if let old = before.first(where: { $0.id == journey.id }) {
            showSaveNote(SaveNote(item: .journey, isSaved: true)) { store.update(old) }
        } else {
            showSaveNote(SaveNote(item: .journey, isSaved: true)) { store.remove(journey) }
        }
    }

    // MARK: - Saved

    /// A saved stop: its stop view, at the street zoom.
    func openSavedStop(_ saved: SavedStop) {
        openStop(saved.target, span: Self.homeSpan)
    }

    /// A saved route: route focus at its stop, narrowed as it was saved.
    func openSavedRoute(_ saved: SavedRouteStop) {
        openFocus(saved.target, centre: saved.stop.coordinate)
    }

    /// The stop view's stop is saved.
    var isStopSaved: Bool {
        guard let stop else { return false }
        return favourites.isSaved(SavedStop(stop.target))
    }

    /// Route focus's route, direction and stop are saved, narrowed to any
    /// destinations: "14 to Dundrum Luas" stays filled after ⇄ twice.
    var isFocusSaved: Bool {
        guard let saved = focus?.savedRoute else { return false }
        return favourites.savedEntry(matching: saved) != nil
    }

    /// The stop view's star: saves the stop (under the server's name once
    /// known), or takes it away.
    func toggleSavedStop() {
        guard let stop else { return }
        let item = SavedStop(stop.target, name: stop.name)
        let store = favourites
        if let index = store.remove(item) {
            showSaveNote(SaveNote(item: .stop, isSaved: false)) { store.save(item, at: index) }
        } else {
            store.save(item)
            showSaveNote(SaveNote(item: .stop, isSaved: true)) { store.remove(item) }
        }
    }

    /// Route focus's star: saves what it shows, or takes away the entry
    /// saved for this route, direction and stop.
    func toggleSavedRoute() {
        guard let item = focus?.savedRoute else { return }
        let store = favourites
        if let existing = store.savedEntry(matching: item), let index = store.remove(existing) {
            showSaveNote(SaveNote(item: .route, isSaved: false)) { store.save(existing, at: index) }
        } else {
            store.save(item)
            showSaveNote(SaveNote(item: .route, isSaved: true)) { store.remove(item) }
        }
    }

    /// Undo on the note: puts the star back as it was.
    func undoSaveNote() {
        let undo = undoSave
        clearSaveNote()
        undo?()
    }

    /// Shows the note and says it to VoiceOver; it goes after 4 s, or while
    /// VoiceOver runs, when the screen changes or the star is tapped again.
    private func showSaveNote(_ note: SaveNote, undo: @escaping () -> Void) {
        saveNoteTask?.cancel()
        saveNoteTask = nil
        saveNote = note
        undoSave = undo
        announce(note.text)
        guard !isVoiceOverRunning() else { return }
        let clock = clock
        let duration = saveNoteDuration
        saveNoteTask = Task { [weak self] in
            guard (try? await clock.sleep(duration)) != nil else { return }
            self?.clearSaveNote()
        }
    }

    private func clearSaveNote() {
        saveNoteTask?.cancel()
        saveNoteTask = nil
        undoSave = nil
        if saveNote != nil { saveNote = nil }
    }

    // MARK: - Timeline camera

    /// Leaving the timeline or Saved for the stop view or focus: remember
    /// the place the rows are (or were about to be) for, so coming back
    /// resumes a fetch for the place the map shows. Saved remembers where
    /// the map was.
    private func leaveTimeline() {
        let span = settledSpan ?? cameraPosition.region?.span ?? Self.homeSpan
        if tab == .saved {
            timelineRegion = MKCoordinateRegion(center: centre, span: span)
            saved.hide()
            return
        }
        timelineRegion = MKCoordinateRegion(center: nearby.pendingCentre ?? nearby.fetchedCentre ?? centre, span: span)
        nearby.pause()
    }

    private func returnToTimeline() {
        screen = .timeline
        if tab == .saved {
            saved.show()
        } else {
            nearby.resume()
        }
        if let timelineRegion {
            cameraPosition = .region(timelineRegion)
            search.near = timelineRegion.center
            // A no-op when the rows are for this place; otherwise (opened
            // before the first fetch) the timeline fetches here.
            if tab == .saved {
                nearby.returnPlaceChanged(to: timelineRegion.center)
            } else {
                nearby.cameraSettled(at: timelineRegion.center)
            }
        }
        timelineRegion = nil
    }
}
