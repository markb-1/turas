import SwiftUI

/// A live vehicle: a small disc in its line's colour with the mode's icon,
/// and a notch on its rim pointing the way it is going when the bearing is
/// known. Small enough to leave the street names around it readable; the
/// route is in the panel's header, so it is not repeated on every vehicle.
struct VehicleMarker: View {
    let mode: TransportMode
    let route: String
    /// Degrees clockwise from north.
    let bearing: Float?

    static let diameter: CGFloat = 24

    private var fill: Color { Theme.mapLineColor(mode: mode, route: route) }

    var body: some View {
        ZStack {
            if let bearing {
                // The notch, drawn first so the disc's ring covers its base.
                Triangle()
                    .fill(fill)
                    .overlay(Triangle().stroke(Theme.card, lineWidth: 1.5))
                    .frame(width: 10, height: 7)
                    .offset(y: -Self.diameter / 2 - 2)
                    .rotationEffect(.degrees(Double(bearing)))
            }
            Circle()
                .fill(fill)
                .frame(width: Self.diameter, height: Self.diameter)
                .overlay(Circle().stroke(Theme.card, lineWidth: 2))
            Image(systemName: mode.iconName)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.badgeTextColor(mode: mode, route: route))
        }
        .frame(width: Self.diameter + 18, height: Self.diameter + 18)
        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
        .accessibilityElement(children: .ignore)
    }
}

/// A triangle pointing up.
private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

#Preview {
    HStack(spacing: 20) {
        VehicleMarker(mode: .bus, route: "39A", bearing: 45)
        VehicleMarker(mode: .train, route: "DART", bearing: 180)
        VehicleMarker(mode: .train, route: "rail", bearing: nil)
    }
    .padding(40)
    .background(Color.gray.opacity(0.2))
}
