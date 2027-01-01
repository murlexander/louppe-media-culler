import SwiftUI

/// How many photos are marked Yes and what can be done with them, and the way to delete those marked No,
/// within reach of the thumb.
struct Tray: View {
    /// The photos marked Yes, and of a card those that are left to import.
    let count: Int
    /// The grid shows them and nothing else.
    let isOnlyYes: Bool
    let isImport: Bool
    /// On a card: how many picks an import would bring now, and how many are in the library already.
    let importCount: Int
    let imported: Int
    /// How many photos Share takes.
    let shared: Int
    /// As wide as a small iPhone.
    let isNarrow: Bool
    let show: () -> Void
    let share: () -> Void
    /// On a card: straight to the import.
    let start: () -> Void
    let album: () -> Void
    /// Not on a card: how many photos Delete No would take.
    let rejects: Int
    let isAlbum: Bool
    let delete: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        bar
            .moves(with: count).moves(with: imported).moves(with: rejects).moves(with: isOnlyYes)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var bar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                // The way back stays when the last mark is taken off in there.
                if count > 0 || isOnlyYes { yesButton }
                if count == 0, imported > 0 {
                    done
                    shareButton
                } else {
                    // The place is kept, so that the bar never comes over the last photos. Until then they are seen and tapped through it.
                    Color.clear.frame(height: 56).allowsHitTesting(false)
                    if count > 0 {
                        if !isImport { albumButton }
                        shareButton
                        if isImport { importButton }
                    }
                }
                if rejects > 0 { deleteButton }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .padding(.top, 8)
    }

    /// Shows them in the grid, where they can be looked at and marked as anywhere else.
    private var yesButton: some View {
        Button(action: show) {
            HStack(spacing: 5) {
                Image(systemName: "checkmark").foregroundStyle(isOnlyYes ? Color.white : .yes)
                // On a card Import carries the number.
                if !isImport { Text("\(count)").rolls(with: count).foregroundStyle(isOnlyYes ? Color.white : .primary) }
            }
            .font(.headline)
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.horizontal, isImport ? 0 : 18)
            .frame(minWidth: 56, minHeight: 56)
            .contentShape(.capsule)
            .glassEffect(.regular.tint(isOnlyYes ? .yesFill : nil).interactive(), in: .capsule)
            // It goes where it stands too. By itself it would fly into the button beside it.
            .glassEffectTransition(.materialize)
            .pointed(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel((isImport ? "To import, " : "Marked Yes, ") + CardWords.count(count))
        .accessibilityAddTraits(isOnlyYes ? .isSelected : [])
        .accessibilityIdentifier("post")
    }
}

extension Tray {
    private var albumButton: some View {
        Button("Add to Album", systemImage: "rectangle.stack.badge.plus", action: album)
            .buttonStyle(TrayCircle())
            .accessibilityIdentifier("add to album")
    }

    /// The largest text leaves no room for it beside Import.
    @ViewBuilder private var shareButton: some View {
        if !isImport || !textSize.isAccessibilitySize {
            ShareButton(count: shared, action: share).buttonStyle(TrayCircle())
        }
    }

    /// The way from the last mark into the library, under the thumb that made the mark.
    private var importButton: some View {
        Button(action: start) {
            // Without a number when the picks were all imported before and the sheet has to ask about them.
            Text(importCount > 0 ? "Import \(importCount)" : "Import")
                .font(.headline).rolls(with: importCount)
                .foregroundStyle(.white)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 20)
                .frame(minHeight: 56)
                .contentShape(.capsule)
                .glassEffect(.regular.tint(.louppeFilledAccent).interactive(), in: .capsule)
                // It fades where it stands. By itself it would shrink to a circle that cuts off its word.
                .glassEffectTransition(.materialize)
                .pointed(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("import picks")
    }

    /// iOS asks before anything goes. It is not filled, because the picks beside it come first.
    private var deleteButton: some View {
        let isShort = textSize.isAccessibilitySize || isNarrow && "\(count)\(rejects)".count > 4
        return Button(action: delete) {
            HStack(spacing: 6) {
                if isShort { Image(systemName: "trash") }
                Text(isShort ? "\(rejects)" : "Delete \(rejects)").rolls(with: rejects)
            }
            .font(.headline)
            .foregroundStyle(Color.no)
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.horizontal, 20)
            .frame(minHeight: 56)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectTransition(.materialize)
            .pointed(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete \(rejects) marked No" + (isAlbum ? " from Photos, not only the album" : ""))
        .accessibilityIdentifier("delete no")
    }

    /// Every pick of this card is in the library. What is left to do with them is an album.
    private var done: some View {
        Button(action: album) {
            HStack(spacing: 8) {
                Label(textSize.isAccessibilitySize ? "\(imported)" : "\(imported) imported", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.yes).monospacedDigit()
                Spacer(minLength: 4)
                Text("Add to Album").foregroundStyle(Color.louppeAccent)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: 56)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
            .pointed(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(imported) imported. Add to album")
        .accessibilityIdentifier("imported picks")
    }
}

/// The whole circle takes the tap, not only the picture in it.
private struct TrayCircle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly)
            .font(.system(size: 19, weight: .medium))
            .frame(width: 56, height: 56)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
            .glassEffectTransition(.materialize)
            .pointed(.circle)
    }
}
