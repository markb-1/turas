import SwiftUI

/// The Saved tab: the saved journeys (each way's best connection, paired
/// on every tick), the saved routes, each a timeline row with its next
/// times at its stop, then the saved stops with the next two routes leaving.
/// A row opens the journey view, route focus or the stop view. Edit reorders and deletes
/// (a row can also be swiped away). Times tick every 5 s against the
/// model's clock and drop out once left, as in the timeline.
struct SavedListView: View {
    @ObservedObject var saved: SavedModel
    let onSelectRoute: (SavedRouteStop) -> Void
    let onSelectStop: (SavedStop) -> Void
    var onSelectJourney: (Journey) -> Void = { _ in }

    @State private var editMode: EditMode = .inactive
    @Environment(\.dynamicTypeSize) private var typeSize

    static let emptyMessage = "Star a stop or route to keep it here. In a route, tap Then… to join it to another."
    /// In place of an item's times when it has not answered for 2 minutes.
    static let staleText = "Couldn't refresh"

    private var list: SavedList { saved.store.saved }

    var body: some View {
        VStack(spacing: Theme.cardSpacing) {
            banner
                .padding(.horizontal, Theme.gutter)
            if list.isEmpty {
                emptyState
                    .padding(.horizontal, Theme.gutter)
                Spacer(minLength: 0)
            } else {
                TimelineView(.periodic(from: .now, by: DepartureFormatting.tick)) { _ in
                    rows(now: saved.now())
                }
            }
        }
        .onChange(of: list.isEmpty) { _, isEmpty in
            if isEmpty { editMode = .inactive }
        }
    }

    private func rows(now: Date) -> some View {
        List {
            if !list.journeys.isEmpty {
                Section {
                    ForEach(list.journeys) { journey in
                        journeyRow(journey, now: now)
                    }
                    .onMove { saved.store.moveJourneys(from: $0, to: $1) }
                    .onDelete { saved.store.deleteJourneys(at: $0) }
                } header: {
                    sectionHeader("Journeys", showsEdit: true)
                }
            }
            if !list.routes.isEmpty {
                Section {
                    ForEach(list.routes) { route in
                        routeRow(route, now: now)
                    }
                    .onMove { saved.store.moveRoutes(from: $0, to: $1) }
                    .onDelete { saved.store.deleteRoutes(at: $0) }
                } header: {
                    sectionHeader("Routes", showsEdit: list.journeys.isEmpty)
                }
            }
            if !list.stops.isEmpty {
                Section {
                    ForEach(list.stops) { stop in
                        stopRow(stop, now: now)
                    }
                    .onMove { saved.store.moveStops(from: $0, to: $1) }
                    .onDelete { saved.store.deleteStops(at: $0) }
                } header: {
                    sectionHeader("Stops", showsEdit: list.journeys.isEmpty && list.routes.isEmpty)
                }
            }
            if let lastUpdated = saved.lastUpdated, saved.status == .loaded {
                Text(ArrivalFormatting.updatedText(since: lastUpdated, now: now))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, $editMode)
        .accessibilityIdentifier("saved.list")
    }

    private func sectionHeader(_ title: String, showsEdit: Bool) -> some View {
        HStack {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.muted)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if showsEdit {
                Button(editMode.isEditing ? "Done" : "Edit") {
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.brand)
                .accessibilityIdentifier("saved.edit")
            }
        }
        .padding(.horizontal, Theme.gutter - 16) // the list's own inset
        .textCase(nil)
    }

    /// Cards on the panel's surface, as in the timeline.
    private func card<Content: View>(_ content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: Theme.cardSpacing / 2, leading: Theme.gutter, bottom: Theme.cardSpacing / 2, trailing: Theme.gutter))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private func journeyRow(_ journey: Journey, now: Date) -> some View {
        card(
            Button {
                guard !editMode.isEditing else { return }
                onSelectJourney(journey)
            } label: {
                JourneyCard(journey: journey, plan: saved.plan(journey, now: now), now: now, onRetry: saved.retry)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("saved.journey.\(journey.id)")
        )
    }

    private func routeRow(_ route: SavedRouteStop, now: Date) -> some View {
        let distance = saved.distanceMetres(to: route.stop)
        // Times not refreshed for 2 minutes go: they would look live.
        let isStale = saved.isStale(route, now: now)
        let arrivals = isStale ? [] : Upcoming.arrivals(saved.arrivals(for: route), now: now)
        let departure = route.departure(from: arrivals, distanceMetres: distance)
        let emptyText = isStale ? Self.staleText : saved.hasAnswer(for: route) ? "None in 90 min" : "Loading…"
        return card(
            Button {
                guard !editMode.isEditing else { return }
                onSelectRoute(route)
            } label: {
                DepartureCard(departure: departure, stopName: route.stop.name, mode: route.mode, now: now,
                              identifierPrefix: "saved.route", showsDistance: distance != nil, emptyText: emptyText)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("saved.route.\(route.id)")
        )
    }

    private func stopRow(_ stop: SavedStop, now: Date) -> some View {
        let board = saved.board(for: stop)
        let caption = StopModel.caption(mode: stop.mode, code: board?.info?.code,
                                        distanceMetres: saved.distanceMetres(to: stop.stop), stopCount: stop.memberIds.count)
        let isStale = saved.isStale(stop, now: now)
        let next = isStale ? [] : Array(Upcoming.departures(board?.departures ?? [], now: now).prefix(2))
        let status: String? = if board == nil {
            "Loading…"
        } else if board?.isGone == true {
            StopModel.goneMessage
        } else if isStale {
            Self.staleText
        } else if next.isEmpty {
            "None in 90 min"
        } else {
            nil
        }
        return card(
            Button {
                guard !editMode.isEditing else { return }
                onSelectStop(stop)
            } label: {
                SavedStopCard(stop: stop, caption: caption, next: next, status: status, now: now,
                              accessibilityLabel: AccessibilityText.savedStop(name: stop.stop.name, caption: caption,
                                                                              departures: next, status: status, now: now))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("saved.stop.\(stop.id)")
        )
    }

    @ViewBuilder
    private var banner: some View {
        switch saved.status {
        case .loading, .loaded:
            EmptyView()
        case .starting:
            StatusBanner(kind: .progress, message: "Turas is starting up…")
        case .failed(let message):
            if let lastUpdated = saved.lastUpdated {
                TimelineView(.periodic(from: .now, by: 10)) { _ in
                    StatusBanner(kind: .warning, message: ArrivalFormatting.updatedText(since: lastUpdated, now: saved.now()),
                                 actionTitle: "Retry", action: saved.retry)
                }
            } else {
                StatusBanner(kind: .warning, message: message, actionTitle: "Retry", action: saved.retry)
            }
        }
    }

    private var emptyState: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "star")
                .font(.title3)
                .foregroundStyle(Theme.brand)
                .accessibilityHidden(true)
            Text(Self.emptyMessage)
                .font(.body)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Theme.cardPadding)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("saved.empty")
    }
}

/// A saved stop: its mode, name and "Stop 400 · 120 m", and the next two
/// routes leaving with their first times. At accessibility type sizes the
/// times move under the name.
private struct SavedStopCard: View {
    let stop: SavedStop
    let caption: String?
    let next: [NearbyDeparture]
    /// In place of the times: loading, gone or nothing leaving.
    let status: String?
    let now: Date
    let accessibilityLabel: String

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: stop.mode.iconName)
                    .font(.body)
                    .foregroundStyle(Theme.brand)
                    .frame(minWidth: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stop.stop.name)
                        .font(.body)
                        .foregroundStyle(Theme.ink)
                    if let caption {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            times
        }
        .padding(Theme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Shows departures from this stop")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var times: some View {
        if let status {
            Text(status)
                .font(.footnote)
                .foregroundStyle(Theme.muted)
        } else {
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
                ForEach(next) { departure in
                    if let first = departure.times.first {
                        HStack(spacing: 6) {
                            RouteBadge(route: departure.route, mode: stop.mode)
                            Text(DepartureFormatting.firstTimeText(at: first.at, now: now))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(Theme.timeColor(for: first.source, cancelled: first.cancelled))
                                .strikethrough(first.cancelled)
                        }
                    }
                }
            }
        }
    }
}
