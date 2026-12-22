import SwiftUI

/// "Then…", a sheet over route focus: where do you get off, then take…,
/// and again for a third leg; then name and save (or add as another way to
/// a journey that already ends there).
struct JourneyBuilderView: View {
    @ObservedObject var builder: JourneyBuilderModel
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(builder.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if builder.canGoBack {
                            Button("Back", action: builder.back)
                                .accessibilityIdentifier("builder.back")
                        } else {
                            Button("Cancel", action: onCancel)
                                .accessibilityIdentifier("builder.cancel")
                        }
                    }
                    // Up here it stays on screen at every text size.
                    ToolbarItem(placement: .confirmationAction) {
                        if builder.step == .save {
                            Button("Save", action: onSave)
                                .disabled(builder.way == nil)
                                .accessibilityIdentifier("builder.save")
                        }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("builder.sheet")
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            legsSoFar
                .padding(.horizontal, Theme.gutter)
            switch builder.step {
            case .getOff: getOffList
            case .thenTake: routeList
            case .save: saveForm
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.surface)
    }

    /// The legs chosen so far, then the one being chosen.
    private var legsSoFar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(builder.legs.enumerated()), id: \.offset) { index, leg in
                    if index > 0 { arrow }
                    RouteBadge(route: leg.route.name, mode: leg.mode)
                    Text(leg.to.name)
                        .font(.caption)
                        .foregroundStyle(Theme.ink)
                }
                if let pending = builder.pending {
                    if !builder.legs.isEmpty { arrow }
                    RouteBadge(route: pending.route.name, mode: pending.mode)
                    Text("from \(pending.from.name)")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityElement(children: .combine)
    }

    private var arrow: some View {
        Image(systemName: "arrow.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.muted)
    }

    private var getOffList: some View {
        List {
            if builder.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else if builder.stopChoices.isEmpty {
                Text("No stops after this one.")
                    .foregroundStyle(Theme.muted)
            }
            ForEach(builder.stopChoices) { choice in
                Button {
                    Task { await builder.getOff(at: choice) }
                } label: {
                    HStack(spacing: 10) {
                        Text(choice.stop.name)
                            .foregroundStyle(Theme.ink)
                        Spacer(minLength: 4)
                        if let station = builder.changeStation(near: choice.stop) {
                            Image(systemName: station.iconName)
                                .foregroundStyle(Theme.brand)
                                .accessibilityLabel("\(station.label) nearby")
                        }
                    }
                }
                .accessibilityIdentifier("builder.stop.\(choice.stop.id)")
            }
        }
        .listStyle(.plain)
    }

    private var routeList: some View {
        List {
            if builder.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else if let failure = builder.failure {
                StatusBanner(kind: .warning, message: failure, actionTitle: "Retry") {
                    Task { if let last = builder.legs.last?.to { await builder.loadRoutes(near: last) } }
                }
            } else if builder.routeChoices.isEmpty {
                Text(JourneyBuilderModel.nothingFound)
                    .foregroundStyle(Theme.muted)
            }
            ForEach(builder.routeChoices) { choice in
                Button {
                    Task { await builder.take(choice) }
                } label: {
                    HStack(spacing: 10) {
                        RouteBadge(route: choice.departure.route, mode: choice.mode)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.departure.headsign.map { "towards \($0)" } ?? NearbyDeparture.unknownDestination)
                                .foregroundStyle(Theme.ink)
                            Text("\(choice.stop.name) · \(DepartureFormatting.walkText(minutes: GeoUtils.walkingMinutes(metres: Double(choice.metres))))")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 4)
                        if choice.isSaved {
                            Image(systemName: "star.fill")
                                .font(.caption)
                                .foregroundStyle(Theme.brand)
                                .accessibilityLabel("Saved")
                        }
                    }
                }
                .accessibilityIdentifier("builder.route.\(choice.id)")
            }
        }
        .listStyle(.plain)
    }

    private var saveForm: some View {
        Form {
            if let existing = builder.existing {
                Toggle(isOn: $builder.addsToExisting) {
                    Text("Add as another way to \(Text(existing.name).italic())")
                }
                .accessibilityIdentifier("builder.addToExisting")
            }
            if !(builder.addsToExisting && builder.existing != nil) {
                Section("Save as") {
                    TextField("Name", text: $builder.name)
                        .accessibilityIdentifier("builder.name")
                }
            }
            if builder.canAddLeg {
                Section {
                    Button("Then… (add another)") {
                        Task { await builder.then() }
                    }
                    .foregroundStyle(Theme.brand)
                    .accessibilityIdentifier("builder.then")
                }
            }
        }
    }
}
