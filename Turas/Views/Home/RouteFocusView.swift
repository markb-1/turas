import SwiftUI

/// The bottom panel in route focus: route, destination, stop and walk
/// time, the ⇄ button, then the next arrivals with live, late and
/// cancelled states.
struct RouteFocusView: View {
    @ObservedObject var focus: RouteFocusModel
    let onBack: () -> Void
    /// ⇄: HomeModel flips, so it can frame the other direction.
    let onFlip: () async -> Void
    /// "Back to timeline", or "Back to stop" when focus came from the stop view.
    var backLabel = "Back to timeline"
    var isSaved = false
    /// The star; nil hides it.
    var onToggleSave: (() -> Void)? = nil
    /// "Saved · Undo" after the star is tapped.
    var saveNote: HomeModel.SaveNote? = nil
    var onUndoSave: () -> Void = {}
    /// "Then…": join this route to the next into a journey; nil hides it.
    var onThen: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.cardSpacing) {
            header
                .padding(.horizontal, Theme.gutter)
            if let onThen, focus.journeyStart != nil, !focus.stopsAfterHighlighted.isEmpty {
                thenButton(onThen)
                    .padding(.horizontal, Theme.gutter)
            }
            // The note is the stack's own child, not an overlay: VoiceOver
            // would take an overlay as part of the scroll view and miss Undo.
            // First, so VoiceOver reaches it before the rows; drawn on top.
            ZStack(alignment: .topTrailing) {
                floatingSaveNote
                    .zIndex(1)
                ScrollView {
                    LazyVStack(spacing: Theme.cardSpacing) {
                        arrivalsSection
                        if let lastUpdated = focus.lastUpdated {
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text(ArrivalFormatting.updatedText(since: lastUpdated, now: focus.now()))
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                    }
                    .padding(.horizontal, Theme.gutter)
                    .padding(.bottom, Theme.gutter)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("focus.panel")
    }

    /// At accessibility type sizes the destination and stop move under the
    /// buttons, where they have the whole width.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 10) {
                backButton
                RouteBadge(route: focus.route.name, mode: focus.mode)
                if !typeSize.isAccessibilitySize { titles }
                Spacer(minLength: 0)
                if let onToggleSave, focus.savedRoute != nil {
                    SaveStar(isSaved: isSaved, item: "route", identifier: "focus.save", action: onToggleSave)
                }
                if focus.canFlip { flipButton }
            }
            if typeSize.isAccessibilitySize { titles }
        }
    }

    private func thenButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Then…", systemImage: "arrow.turn.down.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.brand)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .background(Theme.card, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Joins this route to the one you change to, as a saved journey")
        .accessibilityIdentifier("focus.then")
    }

    private var backButton: some View {
        Button(action: onBack) {
            Image(systemName: "chevron.left")
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.brand)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(backLabel)
        .accessibilityIdentifier("focus.back")
    }

    /// "Saved · Undo" at the top of the list, under the star, so the header
    /// keeps its layout while it shows.
    @ViewBuilder
    private var floatingSaveNote: some View {
        if let saveNote {
            SaveNoteView(note: saveNote, onUndo: onUndoSave)
                .padding(.trailing, Theme.gutter)
                .padding(.top, 2)
                .transition(.opacity)
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(focus.title)
                .font(.body)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(focus.stopLine)
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .fixedSize(horizontal: false, vertical: true) // wrap, never truncate
    }

    private var flipButton: some View {
        Button {
            Task { await onFlip() }
        } label: {
            Image(systemName: "arrow.left.arrow.right")
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge) // the icon must fit its circle
                .foregroundStyle(Theme.brand)
                .frame(width: 44, height: 44)
                .background(Theme.card, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Flip direction")
        .accessibilityIdentifier("focus.flip")
    }

    private var arrivalsSection: some View {
        TimelineView(.periodic(from: .now, by: DepartureFormatting.tick)) { _ in
            let now = focus.now()
            let upcoming = focus.isLoading ? [] : Array(focus.upcoming(now: now).prefix(6))
            // A stack: TimelineView would overlay its content's rows otherwise.
            VStack(spacing: Theme.cardSpacing) {
                ForEach(upcoming) { arrival in
                    arrivalRow(arrival, now: now)
                }
                if upcoming.isEmpty {
                    emptyBanner(focus.emptyState(now: now))
                } else if let errorMessage = focus.errorMessage {
                    StatusBanner(kind: .warning, message: "Couldn't refresh: \(errorMessage)")
                }
            }
        }
    }

    @ViewBuilder
    private func emptyBanner(_ state: RouteFocusModel.EmptyState) -> some View {
        switch state {
        case .loading:
            StatusBanner(kind: .progress, message: "Loading times…")
        case .noTimes:
            StatusBanner(kind: .info, message: "No upcoming times at this stop.")
        case .noStops:
            EmptyView()
        case .failed(let message):
            StatusBanner(kind: .warning, message: message)
        }
    }

    private func arrivalRow(_ arrival: StopArrival, now: Date) -> some View {
        let row = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))
        return row {
            if !typeSize.isAccessibilitySize {
                Image(systemName: arrival.isCancelled ? "xmark.circle.fill" : arrival.source == .live ? focus.mode.iconName : "clock")
                    .font(.caption)
                    .foregroundStyle(Theme.timeColor(for: arrival.source, cancelled: arrival.isCancelled))
                    .frame(width: 20)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(arrival.headsign.map { "To \($0)" } ?? focus.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.ink)
                    .strikethrough(arrival.isCancelled)
                if arrival.isCancelled {
                    Text("Cancelled")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.cancelled)
                } else if let late = DepartureFormatting.lateMinutes(arrival) {
                    Text(DepartureFormatting.lateText(minutes: late))
                        .font(.caption)
                        .foregroundStyle(Theme.late)
                }
            }
            if !typeSize.isAccessibilitySize { Spacer() }
            Text(DepartureFormatting.firstTimeText(at: arrival.predictedArrival, now: now))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.timeColor(for: arrival.source, cancelled: arrival.isCancelled))
                .strikethrough(arrival.isCancelled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.cardPadding)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.arrival(arrival, now: now))
        .accessibilityIdentifier("focus.arrival.\(arrival.id)")
    }
}
