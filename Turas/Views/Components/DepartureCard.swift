import SwiftUI

/// One departures row: badge, destination, stop and distance, and the
/// times. In the stop view the stop line is dropped (the header names the
/// stop). At accessibility type sizes the times move under the text so
/// nothing truncates.
struct DepartureCard: View {
    let departure: NearbyDeparture
    /// The stop under the destination; nil in the stop view.
    let stopName: String?
    let mode: TransportMode
    let now: Date
    /// The panel the card is in, for UI tests: "timeline.row" or "stop.row".
    var identifierPrefix = "timeline.row"
    /// False when the distance is not known (a saved route, no location).
    var showsDistance = true
    /// Said in place of the times when there are none (a saved route
    /// loading, or with nothing coming).
    var emptyText: String? = nil

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    header
                    times(alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    header
                    Spacer(minLength: 8)
                    times(alignment: .trailing)
                }
            }
        }
        .padding(Theme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Shows this route on the map with its next times")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("\(identifierPrefix).\(departure.id)")
    }

    private var accessibilityLabel: String {
        let label = AccessibilityText.departure(departure, stopName: stopName, now: now, showsDistance: showsDistance)
        guard departure.times.isEmpty, let emptyText else { return label }
        return label.replacingOccurrences(of: "No times.", with: "\(emptyText).")
    }

    @ViewBuilder
    private func times(alignment: HorizontalAlignment) -> some View {
        if departure.times.isEmpty, let emptyText {
            Text(emptyText)
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
        } else {
            TimeStack(times: departure.times, now: now, alignment: alignment)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            RouteBadge(route: departure.route, mode: mode)
            VStack(alignment: .leading, spacing: 2) {
                Text(departure.destination)
                    .font(.body)
                    .foregroundStyle(Theme.ink)
                if let stopName {
                    Text(showsDistance ? "\(stopName) · \(DepartureFormatting.distanceText(metres: departure.distanceM))" : stopName)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }
        }
    }
}
