import SwiftUI

/// Explains the location prompt before iOS shows it.
///
/// Both buttons stay on screen at every text size: the card is shown whole
/// when it fits the space it is offered, and otherwise its words scroll
/// above the buttons. The words stop growing where the mode tabs do and the
/// buttons sooner, so the buttons stay side by side (one over the other
/// only on a screen too narrow for that).
struct PrimingCard: View {
    let onAllow: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 12) {
                words
                buttons
            }
            VStack(alignment: .leading, spacing: 12) {
                ScrollView {
                    words
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .modifier(FlashesScrollIndicator())
                .accessibilityIdentifier("home.priming.words")
                buttons
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        // .contain keeps the buttons' own identifiers; a bare container
        // identifier would override them.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.priming")
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("See what's leaving near you", systemImage: "location.fill")
                .font(.headline)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("Turas uses your location to show the stops around you. You can also just move the map.")
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("home.priming.text")
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3) // as the mode tabs
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.cardSpacing) {
                allowButton
                notNowButton
            }
            VStack(alignment: .leading, spacing: Theme.cardSpacing) {
                allowButton
                notNowButton
            }
        }
        // Past this they would stack and leave the words a line or two.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var allowButton: some View {
        Button("Allow location", action: onAllow)
            .buttonStyle(.borderedProminent)
            .tint(Theme.brand)
            .accessibilityIdentifier("home.priming.allow")
    }

    private var notNowButton: some View {
        Button("Not now", action: onNotNow)
            .buttonStyle(.bordered)
            .tint(Theme.muted)
            .accessibilityIdentifier("home.priming.notNow")
    }
}

/// Flashes the scroll bar as the words appear, a hint that more is below
/// (iOS 17.5 and later).
private struct FlashesScrollIndicator: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.5, *) {
            content.scrollIndicatorsFlash(onAppear: true)
        } else {
            content
        }
    }
}
