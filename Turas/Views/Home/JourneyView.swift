import SwiftUI

/// The journey view's panel: every way's next connections (3 per way),
/// merged and sorted by arrival, the best among them, ticked when sure; a tight one arriving
/// earlier stays above it, marked, with where missing it lands. A way with
/// nothing pairing follows, greyed, with the reason. Tapping a leg opens
/// route focus for it. Edit renames, changes walks and deletes ways.
struct JourneyView: View {
    let journey: Journey
    @ObservedObject var saved: SavedModel
    let onBack: () -> Void
    let onSelectLeg: (Journey.Leg) -> Void
    let onUpdate: (Journey) -> Void
    let onDelete: () -> Void

    @State private var isEditing = false
    @Environment(\.dynamicTypeSize) private var typeSize

    static let connectionsPerWay = 3

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.cardSpacing) {
            header
                .padding(.horizontal, Theme.gutter)
            ScrollView {
                TimelineView(.periodic(from: .now, by: DepartureFormatting.tick)) { _ in
                    rows(now: saved.now())
                }
                .padding(.horizontal, Theme.gutter)
                .padding(.bottom, Theme.gutter)
            }
        }
        .sheet(isPresented: $isEditing) {
            JourneyEditView(journey: journey, onDone: { edited in
                isEditing = false
                onUpdate(edited)
            }, onDelete: {
                isEditing = false
                onDelete()
            })
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("journey.panel")
    }

    /// At accessibility sizes the name goes under the buttons, as in route focus.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            buttonRow
            if typeSize.isAccessibilitySize { title }
        }
    }

    private var title: some View {
        Text(journey.name)
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var buttonRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.brand)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to saved")
            .accessibilityIdentifier("journey.back")
            if !typeSize.isAccessibilitySize { title }
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize {
                TimelineView(.periodic(from: .now, by: 10)) { _ in
                    Text(JourneyFormatting.dayAndClock(saved.now()))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                }
            }
            Button("Edit") { isEditing = true }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.brand)
                .frame(minHeight: 44)
                .accessibilityIdentifier("journey.edit")
        }
    }

    private func rows(now: Date) -> some View {
        let plan = saved.plan(journey, now: now)
        let empty = plan.ways.filter { $0.connections.isEmpty }
        return VStack(spacing: Theme.cardSpacing) {
            // Dated from the journey's oldest leg: the tab's other items may be fresh.
            if let since = plan.staleSince {
                StatusBanner(kind: .warning, message: JourneyFormatting.staleText(since: since, now: now),
                             actionTitle: "Retry", action: saved.retry)
            }
            ForEach(plan.rows(perWay: Self.connectionsPerWay)) { connection in
                if let way = journey.ways.first(where: { $0.id == connection.wayId }) {
                    ConnectionRow(connection: connection, way: way, journeyName: journey.name,
                                  isBest: plan.best?.id == connection.id, now: now, onSelectLeg: onSelectLeg)
                }
            }
            ForEach(empty, id: \.wayId) { wayPlan in
                if let way = journey.ways.first(where: { $0.id == wayPlan.wayId }) {
                    emptyWay(way, reason: wayPlan.empty ?? .waiting, now: now)
                }
            }
        }
    }

    private func emptyWay(_ way: Journey.Way, reason: ConnectionPlanner.EmptyReason, now: Date) -> some View {
        let text = JourneyFormatting.emptyText(reason, way: way, now: now)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(way.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                HStack(spacing: 6) {
                    if let leg = reason.leg.flatMap({ way.legs[safe: $0] }) {
                        RouteBadge(route: leg.route.name, mode: leg.mode)
                            .fixedSize()
                            .opacity(0.6)
                    }
                    Text(text)
                        .font(.footnote)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(JourneyFormatting.emptyLabel(reason, way: way, now: now))
                }
            }
            Spacer(minLength: 0)
            if case .notServed = reason {
                Button("Edit") { isEditing = true }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.brand)
            } else if case .failed = reason {
                Button("Retry", action: saved.retry)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.brand)
            }
        }
        .padding(Theme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("journey.empty.\(way.id)")
    }
}

/// One connection in the journey view: its arrival (ticked when best and sure),
/// way and leave time, each leg's departure (tap one for route focus), and
/// the verdict on the change.
private struct ConnectionRow: View {
    let connection: ConnectionPlanner.Connection
    let way: Journey.Way
    let journeyName: String
    let isBest: Bool
    let now: Date
    let onSelectLeg: (Journey.Leg) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    /// The card opens leg 1; each leg's chip opens its own leg.
    var body: some View {
        Button {
            if let first = way.legs.first { onSelectLeg(first) }
        } label: {
            card
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(JourneyFormatting.accessibilityLabel(connection, way: way, journeyName: journeyName, isBest: isBest, now: now)
                            + (connection.isTight ? connection.ifMissed.map { " If missed, arrive \(JourneyFormatting.clock($0))." } ?? "" : ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the first leg")
        .accessibilityActions {
            ForEach(Array(way.legs.enumerated()), id: \.offset) { _, leg in
                Button("Open \(JourneyFormatting.spokenRoute(leg.route.name, mode: leg.mode))") { onSelectLeg(leg) }
            }
        }
        .accessibilityIdentifier("journey.connection.\(connection.id)")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 6) {
            if typeSize.isAccessibilitySize {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if isTicked { tick }
                    arrival
                }
                wayLabel
                if isBest, !isTicked { bestLabel }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    tick.opacity(isTicked ? 1 : 0)
                    arrival
                    wayLabel
                    if isBest, !isTicked { bestLabel }
                    Spacer(minLength: 0)
                }
            }
            legButtons
            VerdictText(connection: connection, way: way)
            if connection.isTight, let ifMissed = connection.ifMissed {
                Text("If missed, arrive \(JourneyFormatting.clock(ifMissed))")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(Theme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    /// Best and sure. A best with a bus nothing tracks is only the best there
    /// is: it says so, without the tick.
    private var isTicked: Bool { isBest && connection.isSure }

    private var bestLabel: some View {
        Text("best")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.brand)
    }

    private var tick: some View {
        Image(systemName: "checkmark")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(Theme.brand)
    }

    /// Never wraps: a time broken at its colon reads as two numbers.
    private var arrival: some View {
        Text(JourneyFormatting.clock(connection.arrive, approximate: connection.arrivalIsApproximate))
            .font(.title3.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Theme.ink)
            .fixedSize()
    }

    private var wayLabel: some View {
        Text(way.label)
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
    }

    /// One line when it fits whole, else (three legs, large text) a line per
    /// leg: neither a badge nor a time is ever cut short.
    @ViewBuilder
    private var legButtons: some View {
        if typeSize.isAccessibilitySize {
            legRow(stacked: true)
        } else {
            ViewThatFits(in: .horizontal) {
                legRow(stacked: false)
                legRow(stacked: true)
            }
        }
    }

    /// Each leg's departure as a button; the leave time at the end.
    private func legRow(stacked: Bool) -> some View {
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            ForEach(Array(connection.rides.enumerated()), id: \.offset) { index, ride in
                if let leg = way.legs[safe: index] {
                    if index > 0, !stacked {
                        Image(systemName: "arrow.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.muted)
                    }
                    Button { onSelectLeg(leg) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                RouteBadge(route: leg.route.name, mode: leg.mode)
                                    .fixedSize()
                                Text(JourneyFormatting.clock(ride.depart.at))
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                    .fixedSize()
                                    .foregroundStyle(ConnectionLegs.color(ride, in: connection))
                                if ConnectionLegs.isLive(ride, in: connection) {
                                    Circle().fill(Theme.brand).frame(width: 5, height: 5)
                                }
                            }
                            if stacked {
                                Text("→ \(leg.to.name)")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.ink)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("journey.leg.\(index)")
                }
            }
            if !stacked { Spacer(minLength: 4) }
            if let leaveBy = connection.leaveBy {
                Text("leave \(JourneyFormatting.clock(leaveBy))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.ink)
            } else if let first = way.legs.first {
                Text("from \(first.from.name)")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
        }
    }
}

/// Edit a journey: its name, each way's walks (to the first stop, and at
/// each change, 0-15 min), the order of the ways; delete a way or the
/// journey. Changing a leg means building the way again.
struct JourneyEditView: View {
    let onDone: (Journey) -> Void
    let onDelete: () -> Void
    @State private var edited: Journey

    init(journey: Journey, onDone: @escaping (Journey) -> Void, onDelete: @escaping () -> Void) {
        self.onDone = onDone
        self.onDelete = onDelete
        _edited = State(initialValue: journey)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Name", text: $edited.name)
                        .accessibilityIdentifier("journey.edit.name")
                }
                ForEach(Array(edited.ways.enumerated()), id: \.element.id) { index, way in
                    Section(way.label) {
                        Stepper(value: startBinding(index), in: 0...30) {
                            Text(way.walkToStart.map { "Walk to \(way.legs[0].from.name): \($0 / 60) min" } ?? "Walk to \(way.legs[0].from.name): not set")
                        }
                        ForEach(Array(way.walks.indices), id: \.self) { change in
                            Stepper(value: walkBinding(index, change), in: 0...(Journey.walkRange.upperBound / 60)) {
                                Text("Walk at \(way.legs[change].to.name): \(way.walks[change] / 60) min")
                            }
                        }
                        if index > 0 {
                            Button("Move up") { edited.ways.swapAt(index, index - 1) }
                                .foregroundStyle(Theme.brand)
                        }
                        Button("Delete this way", role: .destructive) { edited.ways.remove(at: index) }
                    }
                }
                Section {
                    Button("Delete journey", role: .destructive, action: onDelete)
                        .accessibilityIdentifier("journey.edit.delete")
                }
            }
            .navigationTitle("Edit journey")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onDone(edited) }
                        .accessibilityIdentifier("journey.edit.done")
                }
            }
        }
    }

    /// Bindings by index that a delete cannot leave pointing past the end.
    private func startBinding(_ way: Int) -> Binding<Int> {
        Binding(get: { (edited.ways[safe: way]?.walkToStart ?? 0) / 60 },
                set: { if edited.ways.indices.contains(way) { edited.ways[way].walkToStart = $0 * 60 } })
    }

    private func walkBinding(_ way: Int, _ change: Int) -> Binding<Int> {
        Binding(get: { (edited.ways[safe: way]?.walks[safe: change] ?? 0) / 60 },
                set: { if edited.ways[safe: way]?.walks.indices.contains(change) == true { edited.ways[way].walks[change] = $0 * 60 } })
    }
}
