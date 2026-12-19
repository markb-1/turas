import SwiftUI

/// The bottom panel for one stop: back, the stop's name and "Stop 7602 ·
/// 240 m", then one row per route and destination leaving it, soonest
/// first, with the same live, late and cancelled states as the timeline.
struct StopView: View {
    @ObservedObject var stop: StopModel
    let onBack: () -> Void
    let onSelect: (NearbyDeparture) -> Void
    /// "Back to timeline", or "Back to saved" from the Saved tab.
    var backLabel = "Back to timeline"
    var isSaved = false
    /// The star; nil hides it.
    var onToggleSave: (() -> Void)? = nil
    /// "Saved · Undo" after the star is tapped.
    var saveNote: HomeModel.SaveNote? = nil
    var onUndoSave: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.cardSpacing) {
            header
                .padding(.horizontal, Theme.gutter)
            banner
                .padding(.horizontal, Theme.gutter)
            // The note is the stack's own child, not an overlay: VoiceOver
            // would take an overlay as part of the scroll view and miss Undo.
            // First, so VoiceOver reaches it before the rows; drawn on top.
            ZStack(alignment: .topTrailing) {
                floatingSaveNote
                    .zIndex(1)
                ScrollView {
                    LazyVStack(spacing: Theme.cardSpacing) {
                        TimelineView(.periodic(from: .now, by: DepartureFormatting.tick)) { _ in
                            let now = stop.now()
                            ForEach(Upcoming.departures(stop.departures, now: now)) { departure in
                                Button {
                                    onSelect(departure)
                                } label: {
                                    DepartureCard(departure: departure, stopName: nil, mode: stop.target.mode,
                                                  now: now, identifierPrefix: "stop.row")
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("stop.row.\(departure.id)")
                            }
                        }
                        if let lastUpdated = stop.lastUpdated, Self.showsUpdatedFooter(for: stop.status) {
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text(ArrivalFormatting.updatedText(since: lastUpdated, now: stop.now()))
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                    }
                    .padding(.horizontal, Theme.gutter)
                    .padding(.bottom, Theme.gutter)
                }
                .accessibilityIdentifier("stop.list")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stop.panel")
    }

    /// The "Updated N min ago" footer. A failed refresh's banner already
    /// says it, and a stop that left the timetable has no rows to date.
    static func showsUpdatedFooter(for status: StopModel.Status) -> Bool {
        switch status {
        case .failed, .gone: return false
        case .loading, .loaded, .empty, .starting: return true
        }
    }

    /// At accessibility type sizes the name and distance move under the back
    /// button, where they have the whole width.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 10) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.brand)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(backLabel)
                .accessibilityIdentifier("stop.back")

                Image(systemName: stop.target.mode.iconName)
                    .font(.body)
                    .foregroundStyle(Theme.brand)
                    .accessibilityHidden(true)

                if !typeSize.isAccessibilitySize { titles }
                Spacer(minLength: 0)
                if let onToggleSave {
                    SaveStar(isSaved: isSaved, item: "stop", identifier: "stop.save", action: onToggleSave)
                }
            }
            if typeSize.isAccessibilitySize { titles }
        }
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
            Text(stop.name)
                .font(.body)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("stop.name")
            if let caption = stop.caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("stop.caption")
            }
        }
        .fixedSize(horizontal: false, vertical: true) // wrap, never truncate
    }

    @ViewBuilder
    private var banner: some View {
        switch stop.status {
        case .loading:
            StatusBanner(kind: .progress, message: "Finding what's leaving…")
        case .loaded:
            EmptyView()
        case .starting:
            StatusBanner(kind: .progress, message: "Turas is starting up…")
        case .empty:
            StatusBanner(kind: .info, message: StopModel.emptyMessage)
        case .gone:
            StatusBanner(kind: .info, message: StopModel.goneMessage)
        case .failed(let message):
            if let lastUpdated = stop.lastUpdated {
                TimelineView(.periodic(from: .now, by: 10)) { _ in
                    StatusBanner(kind: .warning, message: ArrivalFormatting.updatedText(since: lastUpdated, now: stop.now()),
                                 actionTitle: "Retry", action: stop.retry)
                }
            } else {
                StatusBanner(kind: .warning, message: message, actionTitle: "Retry", action: stop.retry)
            }
        }
    }
}
