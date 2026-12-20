import CoreLocation
import MapKit
import SwiftUI

/// The home screen: the map on the top half with the search box floating
/// over it, and the timeline, search results, the stop view or route
/// focus below.
struct HomeView: View {
    @ObservedObject var model: HomeModel
    @Environment(\.scenePhase) private var scenePhase

    private var isInFocus: Bool { model.screen.isFocus }
    private var isInJourney: Bool { model.screen.isJourney }

    /// The stop the stop view is showing (nil while route focus covers it).
    private var stopTarget: StopTarget? { model.screen.stopTarget }

    /// The screen's height without the keyboard: the map's height comes
    /// from it, so the keyboard never resizes the map.
    @State private var fullHeight: CGFloat = 0

    /// The map is half the screen; the panel is the lower half of the space
    /// above the keyboard, covering the foot of the map while the keyboard is
    /// up. (Halving the map with the keyboard instead made MapKit drop the
    /// route screen's camera move and stop pins when a search result opened
    /// it as the keyboard went.)
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                mapSection
                    .frame(height: (fullHeight > 0 ? fullHeight : proxy.size.height) / 2)
                panel
                    .frame(maxWidth: .infinity, alignment: .top)
                    .frame(height: proxy.size.height / 2, alignment: .top)
                    .background(Theme.surface)
                    .offset(y: proxy.size.height / 2)
            }
        }
        .background {
            GeometryReader { full in
                Color.clear
                    .onAppear { fullHeight = full.size.height }
                    .onChange(of: full.size.height) { _, height in fullHeight = height }
            }
            .ignoresSafeArea(.keyboard)
        }
        .background(Theme.surface)
        .onAppear { model.onAppear() }
        .sheet(isPresented: Binding(get: { model.builder != nil }, set: { if !$0 { model.endBuilder() } })) {
            if let builder = model.builder {
                JourneyBuilderView(builder: builder, onCancel: model.endBuilder, onSave: model.saveJourney)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(to: phase)
        }
    }

    // MARK: - Map

    /// Only the map runs under the status bar; the search field stays in
    /// the safe area so it never sits beneath the clock.
    private var mapSection: some View {
        ZStack(alignment: .top) {
            HomeMap(model: model)
                .ignoresSafeArea(edges: .top)
            SearchField(
                search: model.search,
                isActive: model.screen == .search,
                onBegin: model.beginSearch,
                onCancel: model.cancelSearch
            )
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 8)
        }
        .overlay(alignment: .bottomTrailing) {
            if model.screen.mapFollowsTimeline {
                nearMeButton
                    .padding(Theme.gutter)
            }
        }
    }

    private var nearMeButton: some View {
        Button {
            model.goNearMe()
        } label: {
            Image(systemName: "location.fill")
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge) // the icon must fit its circle
                .foregroundStyle(model.canLocate ? Theme.brand : Theme.muted)
                .frame(width: 44, height: 44)
                .background(Theme.card, in: Circle())
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(!model.canLocate)
        .accessibilityLabel("Near me")
        .accessibilityHint("Moves the map to your location")
        .accessibilityIdentifier("home.nearMe")
    }

    // MARK: - Panel

    private var isQueryEmpty: Bool {
        model.search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Search results show once there is something to search for; with
    /// the box open but empty the timeline stays in view.
    private var showsSearchResults: Bool {
        model.screen == .search && !isQueryEmpty
    }

    /// Whether search results, the stop view or route focus cover the timeline.
    private var coversTimeline: Bool {
        showsSearchResults || isInFocus || stopTarget != nil || isInJourney
    }

    /// The timeline is always mounted, so its scroll position survives
    /// the other panels: they cover it, and while covered it is invisible,
    /// untappable and hidden from VoiceOver (and UI tests).
    ///
    /// No identifier on this container: it would replace the identifiers
    /// of the tabs and buttons inside it.
    private var panel: some View {
        ZStack(alignment: .top) {
            VStack(spacing: Theme.cardSpacing) {
                timelinePanel
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .opacity(coversTimeline ? 0 : 1)
            .allowsHitTesting(!coversTimeline)
            .accessibilityHidden(coversTimeline)

            if showsSearchResults {
                SearchResultsView(
                    search: model.search,
                    mapCentre: model.centre,
                    onSelectRouteThere: model.selectRouteThereResult,
                    onSelectStop: model.selectStopResult,
                    onSelectRoute: model.selectRouteResult,
                    onSelectPlace: model.selectPlaceResult
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Theme.surface)
            } else if isInFocus, let focus = model.focus {
                RouteFocusView(focus: focus, onBack: model.closeFocus, onFlip: model.flipFocus,
                               backLabel: model.stop != nil ? "Back to stop" : model.journeyId != nil ? "Back to journey" : backLabel,
                               isSaved: model.isFocusSaved, onToggleSave: model.toggleSavedRoute,
                               saveNote: model.saveNote.map { $0.item == .route || $0.item == .journey } == true ? model.saveNote : nil, onUndoSave: model.undoSaveNote,
                               onThen: model.beginJourneyBuilder)
                .gesture(
                    DragGesture(minimumDistance: 40)
                        .onEnded { value in
                            if value.translation.height > 80 {
                                model.closeFocus()
                            }
                        }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Theme.surface)
            } else if isInJourney, let journey = model.openJourney {
                JourneyView(journey: journey, saved: model.saved, onBack: model.closeJourney, onSelectLeg: model.openJourneyLeg,
                            onUpdate: model.favourites.update, onDelete: model.deleteOpenJourney)
                    .gesture(
                        DragGesture(minimumDistance: 40)
                            .onEnded { value in
                                if value.translation.height > 80 {
                                    model.closeJourney()
                                }
                            }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Theme.surface)
            } else if stopTarget != nil, let stop = model.stop {
                StopView(stop: stop, onBack: model.closeStop, onSelect: { model.openFocus(departure: $0) },
                         backLabel: backLabel, isSaved: model.isStopSaved, onToggleSave: model.toggleSavedStop,
                         saveNote: model.saveNote?.item == .stop ? model.saveNote : nil, onUndoSave: model.undoSaveNote)
                    .gesture(
                        DragGesture(minimumDistance: 40)
                            .onEnded { value in
                                if value.translation.height > 80 {
                                    model.closeStop()
                                }
                            }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Theme.surface)
            }
        }
        .padding(.top, 8)
    }

    /// Back from the stop view or route focus to the tab beneath.
    private var backLabel: String {
        model.tab == .saved ? "Back to saved" : "Back to timeline"
    }

    @ViewBuilder
    private var timelinePanel: some View {
        if model.showsPrimingCard {
            // First call on the panel's height: at the largest text sizes
            // the card takes what the tabs leave, and the timeline waits
            // for the answer.
            PrimingCard(onAllow: model.allowLocation, onNotNow: model.notNow)
                .padding(.horizontal, Theme.gutter)
                .layoutPriority(1)
        }
        if let note = model.locationNote {
            StatusBanner(kind: .info, message: note)
                .padding(.horizontal, Theme.gutter)
                .accessibilityIdentifier("home.locationNote")
        }
        ModeTabs(selected: model.tab, onSelect: model.selectTab)
            .padding(.horizontal, Theme.gutter)
        if model.tab == .saved {
            SavedListView(saved: model.saved, onSelectRoute: model.openSavedRoute, onSelectStop: model.openSavedStop,
                          onSelectJourney: model.openJourney)
        } else {
            DepartureTimeline(
                nearby: model.nearby,
                mode: model.mode,
                onSelect: { model.openFocus(departure: $0) },
                onRetry: model.nearby.retry
            )
        }
    }
}

/// The home screen's map. It owns the camera's live state, so the frames
/// of a drag re-render the map and its overlay, not the panel below.
private struct HomeMap: View {
    @ObservedObject var model: HomeModel
    /// Metres per point, in steps (`MapLayout`): how pins merge and which
    /// names and route stops show. Nil until the camera first reports.
    @State private var metresPerPoint: Double?
    /// The camera is moving (a drag or an animation): the centre marker lifts.
    @State private var isMapMoving = false
    /// Where the camera is right now, for the radius circle; `model.centre`
    /// only updates when the camera settles.
    @State private var liveCentre: CLLocationCoordinate2D?
    @State private var mapWidth: Double = 0

    /// The marker is an overlay on the map itself, so its tip is the map's
    /// true centre.
    var body: some View {
        map
            .overlay {
                if model.showsCentreMarker {
                    CentreMarker(isLifted: isMapMoving)
                }
            }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { mapWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, width in mapWidth = width }
                }
            }
    }

    private var map: some View {
        Map(position: $model.cameraPosition) {
            UserAnnotation()

            if model.screen.isFocus, let focus = model.focus {
                routeContent(focus)
            } else if model.screen.isJourney {
                if let journey = model.journey, let saved = model.openJourney {
                    journeyContent(journey, saved: saved)
                }
            } else {
                if model.showsCentreMarker {
                    // The mode's radius around the marker: what the timeline looks at.
                    MapCircle(center: liveCentre ?? model.centre, radius: model.mode.nearbyRadiusMetres)
                        .foregroundStyle(Theme.brand.opacity(0.07))
                        .stroke(Theme.brand.opacity(0.3), lineWidth: 1)
                }
                // Saved stops are few and can be any mode: always drawn, named as stations are.
                let isSaved = model.tab == .saved
                ForEach(MapLayout.pinGroups(model.mapPins, metresPerPoint: metresPerPoint,
                                            hidingBeyond: isSaved ? nil : MapLayout.pinScaleLimit(for: model.mode),
                                            namingWithin: MapLayout.labelScale(for: isSaved ? .luas : model.mode))) { group in
                    pinAnnotation(group)
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .onMapCameraChange(frequency: .continuous) { context in
            liveCentre = context.region.center
            if !isMapMoving {
                isMapMoving = true
                model.mapStartedMoving()
            }
            updateScale(context.region)
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            liveCentre = context.region.center
            isMapMoving = false
            updateScale(context.region)
            // The span lets closing the stop view or focus restore the user's zoom.
            model.mapCameraSettled(centre: context.region.center, span: context.region.span)
        }
        .accessibilityIdentifier("home.map")
    }

    private func updateScale(_ region: MKCoordinateRegion) {
        let scale = MapLayout.metresPerPoint(span: region.span, latitude: region.center.latitude, width: mapWidth)
        if scale != metresPerPoint {
            metresPerPoint = scale
        }
    }

    /// The route screen: the line (cased so it reads on any map), its stops,
    /// the vehicles going the screen's way and the open stop on top.
    @MapContentBuilder
    private func routeContent(_ focus: RouteFocusModel) -> some MapContent {
        let tint = Theme.mapLineColor(mode: focus.mode, route: focus.route.name)
        if let shape = focus.shape {
            let line = shape.clCoordinates
            MapPolyline(coordinates: line)
                .stroke(Theme.card, style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: line)
                .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
        ForEach(MapLayout.routeStops(focus.lineStops, open: focus.highlightedStop?.id, metresPerPoint: metresPerPoint), id: \.id) { stop in
            Annotation(stop.name, coordinate: stop.coordinate, anchor: .center) {
                RouteStopDot(tint: tint)
            }
            .annotationTitles(.hidden)
        }
        ForEach(focus.mapVehicles(now: focus.now())) { vehicle in
            Annotation(vehicle.routeId, coordinate: vehicle.coordinate, anchor: .center) {
                VehicleMarker(mode: vehicle.mode, route: vehicle.routeId, bearing: vehicle.bearing)
                    .accessibilityLabel(AccessibilityText.vehicle(mode: vehicle.mode, routeId: vehicle.routeId, bearing: vehicle.bearing))
                    .accessibilityIdentifier("map.vehicle.\(vehicle.id)")
            }
            .annotationTitles(.hidden)
        }
        if let stop = focus.highlightedStop {
            Annotation(stop.name, coordinate: stop.coordinate, anchor: .center) {
                StopPin(name: stop.name, showsLabel: true, isHighlighted: true, tint: tint)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(AccessibilityText.stop(name: stop.name))
                    .accessibilityIdentifier("map.focusStop")
            }
            .annotationTitles(.hidden)
        }
    }

    /// The journey view: each leg's part of its line (cased, in the line
    /// colour), the stops where legs start and end, and leg 1's vehicle for
    /// each way's next connections.
    @MapContentBuilder
    private func journeyContent(_ journey: JourneyModel, saved: Journey) -> some MapContent {
        ForEach(journey.lines) { line in
            MapPolyline(coordinates: line.coordinates)
                .stroke(Theme.card, style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: line.coordinates)
                .stroke(Theme.mapLineColor(mode: line.mode, route: line.route), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
        ForEach(journey.stops, id: \.id) { stop in
            Annotation(stop.name, coordinate: stop.coordinate, anchor: .center) {
                StopPin(name: stop.name, showsLabel: (metresPerPoint ?? 0) < 8, isHighlighted: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(AccessibilityText.stop(name: stop.name))
            }
            .annotationTitles(.hidden)
        }
        let trips = model.plannedFirstTrips(saved)
        ForEach(journey.vehicles(onTrips: trips)) { vehicle in
            Annotation(vehicle.routeId, coordinate: vehicle.coordinate, anchor: .center) {
                VehicleMarker(mode: vehicle.mode, route: vehicle.routeId, bearing: vehicle.bearing)
                    .accessibilityLabel(AccessibilityText.vehicle(mode: vehicle.mode, routeId: vehicle.routeId, bearing: vehicle.bearing))
                    .accessibilityIdentifier("map.vehicle.\(vehicle.id)")
            }
            .annotationTitles(.hidden)
        }
    }

    /// A stop pin: tapping it opens the stop view (or switches it to this
    /// stop). A dot for several stops zooms in until they come apart.
    private func pinAnnotation(_ group: MapLayout.PinGroup) -> some MapContent {
        Annotation(group.pins[0].target.name, coordinate: group.coordinate, anchor: .center) {
            if group.pins.count == 1, let pin = group.pins.first {
                StopPin(name: pin.target.name, showsLabel: group.showsLabel, isHighlighted: pin.isHighlighted, isSaved: pin.isSaved)
                    .onTapGesture { model.openStop(pin.target) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(AccessibilityText.stop(name: pin.target.name) + (pin.isSaved ? ", saved" : ""))
                    .accessibilityHint("Shows departures from this stop")
                    .accessibilityAddTraits(pin.isHighlighted ? [.isButton, .isSelected] : .isButton)
                    .accessibilityIdentifier("map.pin.\(pin.id)")
            } else {
                StopPin(name: "", showsLabel: false, count: group.pins.count)
                    .onTapGesture { model.spread(group) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(AccessibilityText.stops(names: group.pins.map(\.target.name)))
                    .accessibilityHint("Zooms in to show each stop")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("map.group.\(group.id)")
            }
        }
        .annotationTitles(.hidden)
    }
}

private extension HomeModel.Screen {
    var isFocus: Bool {
        if case .focus = self { return true }
        return false
    }

    var isJourney: Bool {
        if case .journey = self { return true }
        return false
    }

    /// The stop the stop view is showing (nil while route focus covers it).
    var stopTarget: StopTarget? {
        if case .stop(let target) = self { return target }
        return nil
    }

    /// The map shows the timeline's surroundings: marker, circle, near me.
    var mapFollowsTimeline: Bool {
        !isFocus && stopTarget == nil && !isJourney
    }
}
