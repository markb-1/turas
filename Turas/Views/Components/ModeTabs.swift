import SwiftUI

/// Saved / Bus / Luas / Train. The selected tab is brand on card. At
/// accessibility type sizes the icon sits over the label, which keeps the
/// words whole, and both stop growing at a size four tabs can hold.
struct ModeTabs: View {
    let selected: HomeTab
    let onSelect: (HomeTab) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: Theme.cardSpacing) {
            ForEach(HomeTab.allCases) { tab in
                let isSelected = tab == selected
                Button {
                    onSelect(tab)
                } label: {
                    label(tab)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75) // "Saved" whole at the largest sizes
                        .padding(.horizontal, typeSize.isAccessibilitySize ? 4 : 8)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(isSelected ? Theme.brand : Theme.card,
                                    in: RoundedRectangle(cornerRadius: typeSize.isAccessibilitySize ? Theme.cardRadius : 100, style: .continuous))
                        .foregroundStyle(isSelected ? Color.white : Theme.ink)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.label)
                .accessibilityHint(tab.mode.map { "Shows what's leaving by \($0.label.lowercased())" } ?? "Shows your saved stops and routes")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("home.tab.\(tab.rawValue)")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    @ViewBuilder
    private func label(_ tab: HomeTab) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 2) {
                Image(systemName: tab.iconName)
                Text(tab.label)
            }
        } else {
            Label(tab.label, systemImage: tab.iconName)
        }
    }
}
