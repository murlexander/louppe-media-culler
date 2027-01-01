import SwiftUI

/// The photos marked Yes, and the way to delete those marked No, within reach of the thumb.
struct Tray: View {
    let picks: [String]
    var isImport = false
    /// On a card: how many picks an import would bring now, and how many are in the library already.
    var importCount = 0
    var imported = 0
    /// How many photos Share takes, which are those shown here.
    var shared = 0
    var share: () -> Void = {}
    let open: () -> Void
    /// On a card: straight to the import, and to an album for what is imported.
    var start: () -> Void = {}
    var album: () -> Void = {}
    /// Not on a card: how many photos Delete No would take.
    var rejects = 0
    var isAlbum = false
    var delete: () -> Void = {}
    /// The picks stand beside the grid, and the bar has nothing but the photos marked No.
    var isBesidePicks = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Group { if !isBesidePicks || rejects > 0 { bar } }
            // The first mark brings the bar and each next one its picture.
            .moves(with: picks).moves(with: imported).moves(with: rejects)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var bar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if picks.isEmpty, imported > 0 {
                    done
                    shareButton
                } else if picks.isEmpty {
                    // The place is kept, so that the bar never comes over the last photos. Until then they are seen and tapped through it.
                    Color.clear.frame(height: 56).allowsHitTesting(false)
                } else {
                    Button(action: open) { strip }
                        .buttonStyle(.plain)
                        .accessibilityLabel((isImport ? "To import, " : "Marked Yes, ") + CardWords.count(picks.count))
                        .accessibilityIdentifier("post")
                    shareButton
                    if isImport { importButton }
                }
                // Made anew with the first pick. SwiftUI would go on telling VoiceOver that it fills the whole bar.
                if rejects > 0 { deleteButton.id(picks.isEmpty) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .padding(.top, 8)
    }

    private var strip: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal) {
                // Of a card there may be a thousand.
                LazyHStack(spacing: 3) {
                    ForEach(picks, id: \.self) { id in
                        LibraryImage(id: id, size: .tile(200)).frame(width: 40, height: 44).clipShape(.rect(cornerRadius: 6))
                    }
                }
                .frame(height: 44)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.trailing)
            .defaultScrollAnchor(.leading, for: .alignment)
            .clipShape(.rect(cornerRadius: 8))
            .allowsHitTesting(false)
            // On a card the button beside the row carries the count.
            if !isImport {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").foregroundStyle(Color.yes)
                    Text("\(picks.count)").rolls(with: picks.count)
                }
                .font(.headline).fixedSize()
            }
        }
        .padding(.leading, 14).padding(.trailing, 18)
        .frame(minHeight: 56)
        .contentShape(.capsule)
        .glassEffect(.regular.interactive(), in: .capsule)
        // It goes where it stands too. By itself it would fly into Delete beside it, over that word.
        .glassEffectTransition(.materialize)
        .pointed(.capsule)
    }
}

extension Tray {
    /// The largest text leaves no room for it beside Import. It is in the list of picks too.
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
        Button(action: delete) {
            HStack(spacing: 6) {
                if textSize.isAccessibilitySize { Image(systemName: "trash") }
                Text(textSize.isAccessibilitySize ? "\(rejects)" : "Delete \(rejects)").rolls(with: rejects)
            }
            .font(.headline)
            .foregroundStyle(Color.no)
            .lineLimit(1).fixedSize()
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
