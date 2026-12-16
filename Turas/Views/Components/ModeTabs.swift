import SwiftUI

/// Bus / Luas / Train. The selected tab is brand on card. At
/// accessibility type sizes the icon sits over the label, which keeps the
/// words whole, and both stop growing at a size three tabs can hold.
struct ModeTabs: View {
    let selected: TransportMode
    let onSelect: (TransportMode) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: Theme.cardSpacing) {
            ForEach(TransportMode.allCases) { mode in
                let isSelected = mode == selected
                Button {
                    onSelect(mode)
                } label: {
                    label(mode)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .padding(.horizontal, typeSize.isAccessibilitySize ? 6 : 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(isSelected ? Theme.brand : Theme.card,
                                    in: RoundedRectangle(cornerRadius: typeSize.isAccessibilitySize ? Theme.cardRadius : 100, style: .continuous))
                        .foregroundStyle(isSelected ? Color.white : Theme.ink)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.label)
                .accessibilityHint("Shows what's leaving by \(mode.label.lowercased())")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("home.tab.\(mode.rawValue)")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    @ViewBuilder
    private func label(_ mode: TransportMode) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 2) {
                Image(systemName: mode.iconName)
                Text(mode.label)
            }
        } else {
            Label(mode.label, systemImage: mode.iconName)
        }
    }
}
