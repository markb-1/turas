import SwiftUI

/// The star in the stop view's and route focus's headers: hollow, or filled
/// in brand once saved. One tap saves or takes away.
struct SaveStar: View {
    let isSaved: Bool
    /// "stop" or "route", for VoiceOver.
    let item: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isSaved ? "star.fill" : "star")
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge) // the icon must fit its circle
                .foregroundStyle(Theme.brand)
                .frame(width: 44, height: 44)
                .background(Theme.card, in: Circle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSaved ? "Saved" : "Save \(item)")
        .accessibilityHint(isSaved ? "Removes it from Saved" : "Keeps it in the Saved tab")
        .accessibilityAddTraits(isSaved ? [.isSelected] : [])
        .accessibilityIdentifier(identifier)
    }
}

/// "Saved · Undo" (or "Removed · Undo") under the star for a few seconds
/// after it is tapped: ink on the surface colour, so it stands out from the
/// cards it floats over in light and dark.
struct SaveNoteView: View {
    let note: HomeModel.SaveNote
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(note.text)
            Text("·")
                .accessibilityHidden(true)
            Button("Undo", action: onUndo)
                .fontWeight(.bold)
                .underline()
                .accessibilityIdentifier("save.undo")
        }
        .font(.footnote)
        .lineLimit(1)
        .fixedSize()
        .dynamicTypeSize(...DynamicTypeSize.accessibility1) // a passing note, not the content
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .foregroundStyle(Theme.surface)
        .background(Theme.ink, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("save.note")
    }
}
