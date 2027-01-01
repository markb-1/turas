import SwiftUI

/// A saved journey on the Saved tab: its name and best way, then one line
/// per way with that way's best connection (leave time, each leg's time,
/// arrival, the verdict on the change) and a bar per way on a shared time
/// axis from now to the latest arrival shown, so the right-hand ends compare
/// at a glance. A way with nothing pairing stays, greyed, with the reason.
/// At accessibility sizes the bars go and each leg is a line of text.
struct JourneyCard: View {
    let journey: Journey
    let plan: ConnectionPlanner.Plan
    let now: Date
    /// Asks again, where a way's times are old or never came.
    var onRetry: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize

    /// Each way with the connection it shows: its own best, else its first.
    private var rows: [(way: Journey.Way, plan: ConnectionPlanner.WayPlan?, shown: ConnectionPlanner.Connection?)] {
        journey.ways.map { way in
            let wayPlan = plan.ways.first { $0.wayId == way.id }
            return (way, wayPlan, wayPlan?.shown)
        }
    }

    private var bestWay: Journey.Way? {
        plan.best.flatMap { best in journey.ways.first { $0.id == best.wayId } }
    }

    var body: some View {
        let rows = rows
        let axisEnd = rows.compactMap(\.shown?.arrive).max() ?? now
        VStack(alignment: .leading, spacing: 10) {
            header
            ForEach(rows, id: \.way.id) { row in
                wayRow(row.way, plan: row.plan, shown: row.shown, axisEnd: axisEnd)
            }
        }
        .padding(Theme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(rows))
        .accessibilityHint("Shows the next connections")
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            if let onRetry, rows.contains(where: { canRetry($0.plan) }) {
                Button("Retry", action: onRetry)
            }
        }
    }

    private var header: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(journey.name)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.ink)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
            if let bestWay, journey.ways.count > 1 {
                Text("best: \(bestWay.label)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.brand)
            }
        }
    }

    @ViewBuilder
    private func wayRow(_ way: Journey.Way, plan: ConnectionPlanner.WayPlan?, shown: ConnectionPlanner.Connection?,
                        axisEnd: Date) -> some View {
        let titles = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        VStack(alignment: .leading, spacing: 4) {
            titles {
                Text(way.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(shown == nil ? Theme.muted : Theme.ink)
                if let shown, !typeSize.isAccessibilitySize {
                    Text(ConnectionLegs.leaveText(shown, way: way, now: now, asClock: !shown.judged) ?? "")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                if let shown {
                    Text("arrive \(JourneyFormatting.clock(shown.arrive, approximate: shown.arrivalIsApproximate))")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(shown.judged ? Theme.ink : Theme.muted)
                }
            }
            if let shown {
                ConnectionLegs(connection: shown, way: way, now: now, stacked: typeSize.isAccessibilitySize, leaveAsClock: !shown.judged,
                               showsLeave: typeSize.isAccessibilitySize)
                VerdictText(connection: shown, way: way)
                if !typeSize.isAccessibilitySize {
                    WayBar(connection: shown, way: way, start: now, end: axisEnd)
                        .opacity(shown.judged ? 1 : 0.35)
                        .frame(height: 8)
                        .padding(.top, 2)
                }
            } else {
                HStack(spacing: 6) {
                    if let leg = plan?.empty?.leg.flatMap({ way.legs[safe: $0] }) {
                        RouteBadge(route: leg.route.name, mode: leg.mode)
                            .opacity(0.6)
                    }
                    Text(JourneyFormatting.emptyText(plan?.empty ?? .waiting, way: way, now: now))
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .failed = plan?.empty { retryButton }
                }
            }
            if let since = plan?.staleSince {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(JourneyFormatting.staleText(since: since, now: now))
                        .font(.caption)
                        .foregroundStyle(Theme.late)
                        .fixedSize(horizontal: false, vertical: true)
                    retryButton
                }
            }
        }
        .accessibilityIdentifier("journey.way.\(way.id)")
    }

    private func canRetry(_ plan: ConnectionPlanner.WayPlan?) -> Bool {
        if case .failed = plan?.empty { return true }
        return plan?.staleSince != nil
    }

    /// A button of its own on the card (VoiceOver has it as an action).
    @ViewBuilder
    private var retryButton: some View {
        if let onRetry {
            Button("Retry", action: onRetry)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.brand)
                .buttonStyle(.borderless)
        }
    }

    private func accessibilityLabel(_ rows: [(way: Journey.Way, plan: ConnectionPlanner.WayPlan?, shown: ConnectionPlanner.Connection?)]) -> String {
        var parts = [journey.name + "."]
        for row in rows {
            if let shown = row.shown {
                parts.append(JourneyFormatting.accessibilityLabel(shown, way: row.way, journeyName: journey.name,
                                                                  isBest: plan.best?.id == shown.id && journey.ways.count > 1, now: now))
            } else {
                let label = row.way.label
                parts.append("\(label.prefix(1).uppercased())\(label.dropFirst()): "
                             + JourneyFormatting.emptyLabel(row.plan?.empty ?? .waiting, way: row.way, now: now) + ".")
            }
            if let since = row.plan?.staleSince {
                parts.append(JourneyFormatting.staleText(since: since, now: now).replacingOccurrences(of: " · ", with: ", ") + ".")
            }
        }
        return parts.joined(separator: " ")
    }
}

/// Each leg's route and departure, "[14] 21:49 → [Green] 22:02", with the
/// leave time; stacked (or when that line does not fit whole: three legs,
/// large text), one leg a line with where it gets off.
struct ConnectionLegs: View {
    let connection: ConnectionPlanner.Connection
    let way: Journey.Way
    let now: Date
    var stacked = false
    /// The journey view's "leave 07:27" instead of a countdown.
    var leaveAsClock = false
    /// The card puts the leave time beside the way's name instead.
    var showsLeave = true

    var body: some View {
        if stacked {
            lines
        } else {
            ViewThatFits(in: .horizontal) {
                line
                lines
            }
        }
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let leave = leaveText { caption(leave) }
            ForEach(Array(connection.rides.enumerated()), id: \.offset) { index, ride in
                if let leg = way.legs[safe: index] {
                    // The destination has its own line, so no time is
                    // squeezed into breaking at its colon.
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            RouteBadge(route: leg.route.name, mode: leg.mode)
                            time(ride)
                        }
                        Text("→ \(leg.to.name) \(JourneyFormatting.clock(ride.arrive.at, approximate: ride.arrive.isApproximate))")
                            .font(.subheadline)
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var line: some View {
        HStack(spacing: 6) {
            ForEach(Array(connection.rides.enumerated()), id: \.offset) { index, ride in
                if index > 0 {
                    Image(systemName: "arrow.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.muted)
                }
                if let leg = way.legs[safe: index] {
                    RouteBadge(route: leg.route.name, mode: leg.mode)
                        .fixedSize()
                    time(ride)
                }
            }
            Spacer(minLength: 4)
            if let leave = leaveText { caption(leave) }
        }
    }

    private var leaveText: String? {
        showsLeave ? Self.leaveText(connection, way: way, now: now, asClock: leaveAsClock) : nil
    }

    /// "leave in 6 min" (or "leave 07:27"), or without a walk to the first
    /// stop, "from Ballinteer Pk".
    static func leaveText(_ connection: ConnectionPlanner.Connection, way: Journey.Way, now: Date, asClock: Bool) -> String? {
        guard let leaveBy = connection.leaveBy else {
            return way.legs.first.map { "from \($0.from.name)" }
        }
        return asClock ? "leave \(JourneyFormatting.clock(leaveBy))" : JourneyFormatting.leaveText(leaveBy, now: now)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .lineLimit(stacked ? nil : 1)
    }

    /// Live, from an answer fresh enough to say so.
    static func isLive(_ ride: Ride, in connection: ConnectionPlanner.Connection) -> Bool {
        connection.judged && ride.depart.source == .live && !ride.untracked
    }

    /// The time's colour by its source; muted when nothing reports for it
    /// or the answer is too old.
    static func color(_ ride: Ride, in connection: ConnectionPlanner.Connection) -> Color {
        connection.judged && !ride.untracked ? Theme.timeColor(for: ride.depart.source, cancelled: ride.cancelled) : Theme.muted
    }

    /// A departure in its source's style, with the live dot.
    private func time(_ ride: Ride) -> some View {
        HStack(spacing: 2) {
            Text(JourneyFormatting.clock(ride.depart.at))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .fixedSize()
            if ConnectionLegs.isLive(ride, in: connection) {
                Circle()
                    .frame(width: 5, height: 5)
            }
        }
        .foregroundStyle(ConnectionLegs.color(ride, in: connection))
    }
}

/// The verdict on a connection's changes: "✓ 5 min to change" in brand; a
/// tight change in `Theme.late`; muted, without a tick, when a bus or train
/// is not tracked. Nothing when the data is too old to judge. On one line
/// if it fits, the fallback's mode going first, else wrapped.
struct VerdictText: View {
    let connection: ConnectionPlanner.Connection
    let way: Journey.Way

    var body: some View {
        if let text = JourneyFormatting.verdictText(connection, way: way),
           let short = JourneyFormatting.verdictText(connection, way: way, short: true) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
                    .accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    Text(text).lineLimit(1)
                    Text(short).lineLimit(1)
                    Text(text).fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
            }
            .foregroundStyle(connection.isTight ? Theme.late : connection.isSure ? Theme.brand : Theme.muted)
        }
    }

    private var icon: String {
        connection.isTight ? "exclamationmark.triangle.fill" : connection.isSure ? "checkmark" : "questionmark.circle"
    }
}

/// One way's connection on the card's time axis: walks dotted, rides in the
/// line colour, waits pale.
struct WayBar: View {
    let connection: ConnectionPlanner.Connection
    let way: Journey.Way
    let start: Date
    let end: Date

    var body: some View {
        Canvas { context, size in
            let segments = JourneyBar.segments(connection, walks: way.plannerWalks, now: start)
            let midY = size.height / 2
            for segment in segments {
                let x0 = JourneyBar.fraction(segment.start, start: start, end: end) * size.width
                let x1 = JourneyBar.fraction(segment.end, start: start, end: end) * size.width
                guard x1 > x0 else { continue }
                switch segment.kind {
                case .walk:
                    var path = Path()
                    path.move(to: CGPoint(x: x0, y: midY))
                    path.addLine(to: CGPoint(x: x1, y: midY))
                    context.stroke(path, with: .color(Theme.muted), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 3]))
                case .wait:
                    let rect = CGRect(x: x0, y: midY - 2, width: x1 - x0, height: 4)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Theme.muted.opacity(0.3)))
                case .ride(let index):
                    let leg = way.legs[safe: index]
                    let colour = leg.map { Theme.mapLineColor(mode: $0.mode, route: $0.route.name) } ?? Theme.brand
                    let rect = CGRect(x: x0, y: 0, width: max(x1 - x0, 3), height: size.height)
                    context.fill(Path(roundedRect: rect, cornerRadius: size.height / 2), with: .color(colour))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
