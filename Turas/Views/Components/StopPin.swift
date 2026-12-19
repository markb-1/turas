import SwiftUI

/// A stop on the map: a small dot drawn at the stop itself (the annotation
/// is anchored at its centre), named underneath when there is room; larger
/// when it is the open stop. Several stops too close to tell apart are one
/// dot with a second peeking out behind it. A saved stop's dot is larger
/// and carries a star. The tap area is 44 pt whatever the dot's size.
struct StopPin: View {
    let name: String
    let showsLabel: Bool
    var isHighlighted = false
    /// How many stops the dot stands for (VoiceOver says the number).
    var count = 1
    var tint: Color = Theme.brand
    var isSaved = false

    static let tapSize: CGFloat = 44

    private var diameter: CGFloat {
        if count > 1 { return 13 }
        if isSaved { return isHighlighted ? 22 : 17 }
        return isHighlighted ? 18 : 10
    }

    var body: some View {
        ZStack {
            if count > 1 {
                dot.offset(x: 3, y: -3)
            }
            dot
        }
        .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
        .frame(width: Self.tapSize, height: Self.tapSize)
        .contentShape(Rectangle())
        // The name hangs below the dot without moving the dot off the stop.
        .overlay(alignment: .top) {
            if showsLabel {
                Text(name)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge) // a map label, not body text
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Theme.card.opacity(0.92), in: Capsule())
                    .fixedSize()
                    .offset(y: Self.tapSize / 2 + diameter / 2 + 1)
                    .allowsHitTesting(false)
            }
        }
    }

    private var dot: some View {
        Circle()
            .fill(tint)
            .frame(width: diameter, height: diameter)
            .overlay(Circle().stroke(Theme.card, lineWidth: isHighlighted ? 3 : 1.5))
            .overlay {
                if isSaved, count == 1 {
                    Image(systemName: "star.fill")
                        .font(.system(size: diameter * 0.55, weight: .bold))
                        .foregroundStyle(Color.white)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// A route's stop along its line: a small ring in the line's colour.
struct RouteStopDot: View {
    let tint: Color

    var body: some View {
        Circle()
            .fill(Theme.card)
            .frame(width: 8, height: 8)
            .overlay(Circle().stroke(tint, lineWidth: 2))
            .accessibilityHidden(true)
    }
}

#Preview {
    HStack(spacing: 30) {
        StopPin(name: "College Green", showsLabel: true)
        StopPin(name: "Dame Street", showsLabel: true, isHighlighted: true)
        StopPin(name: "", showsLabel: false, count: 3)
        StopPin(name: "Saved", showsLabel: true, isSaved: true)
        RouteStopDot(tint: Theme.luasRed)
    }
    .padding(40)
    .background(Color.gray.opacity(0.2))
}
