import SwiftUI

/// The bottom panel in route focus: route, destination, stop and walk
/// time, the ⇄ button, then the next arrivals with live, late and
/// cancelled states.
struct RouteFocusView: View {
    @ObservedObject var focus: RouteFocusModel
    let onBack: () -> Void
    /// "Back to timeline", or "Back to stop" when focus came from the stop view.
    var backLabel = "Back to timeline"

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.cardSpacing) {
            header
                .padding(.horizontal, Theme.gutter)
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
                if focus.canFlip { flipButton }
            }
            if typeSize.isAccessibilitySize { titles }
        }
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

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(focus.headsign.map { "To \($0)" } ?? "Direction \(focus.direction)")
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
            Task { await focus.flipDirection() }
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
            let upcoming = focus.isLoading ? [] : Array(Upcoming.arrivals(focus.arrivals, now: now).prefix(6))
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
                Text(arrival.headsign.map { "To \($0)" } ?? "To \(focus.headsign ?? "Direction \(focus.direction)")")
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
