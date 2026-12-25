import SwiftUI

enum Carousel { static let limit = 20 }

/// The post so far, within reach of the thumb.
struct Tray: View {
    let picks: [String]
    let canUndo: Bool
    /// Photos on a card are imported, so no carousel limits them.
    var isImport = false
    /// Whether a hold slides through a stack or to the photos beside it.
    var isGrouped = false
    /// Whether there is a photo to hold.
    var showsHint = true
    /// On a card: how many picks an import would bring now, and how many are in the library already.
    var importCount = 0
    var imported = 0
    let undo: () -> Void
    let open: () -> Void
    /// On a card: straight to the import, and to an album for what is imported.
    var start: () -> Void = {}
    var album: () -> Void = {}
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if canUndo {
                    Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.medium))
                        .frame(width: 56, height: 56)
                        .contentShape(.circle)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                if picks.isEmpty, imported > 0 {
                    done
                } else if picks.isEmpty, !showsHint {
                    Spacer(minLength: 0)
                } else if picks.isEmpty {
                    Text(textSize.isAccessibilitySize ? "Hold a photo, slide up to pick it" : isGrouped ? "Hold a photo to see it large. Slide up to pick it\(isImport ? " for the import" : "")." : "Hold a photo to see it large. Slide sideways for the next one, up to pick it\(isImport ? " for the import" : "").")
                        .font(.subheadline.weight(.medium))
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .glassEffect(in: .rect(cornerRadius: 28))
                } else {
                    Button(action: open) { strip }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isImport ? "To import, \(picks.count) picks" : "Post, \(picks.count) of \(Carousel.limit) picks")
                        .accessibilityIdentifier("post")
                    if isImport { importButton }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .padding(.top, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var strip: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal) {
                HStack(spacing: 3) {
                    ForEach(picks, id: \.self) { id in
                        LibraryImage(id: id, size: .tile(200)).frame(width: 40, height: 44).clipShape(.rect(cornerRadius: 6))
                    }
                }
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.trailing)
            .defaultScrollAnchor(.leading, for: .alignment)
            .clipShape(.rect(cornerRadius: 8))
            .allowsHitTesting(false)
            // On a card the button beside the row carries the count.
            if !isImport { PickCount(count: picks.count).font(.headline) }
        }
        .padding(.leading, 14).padding(.trailing, 18)
        .frame(minHeight: 56)
        .contentShape(.capsule)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

extension Tray {
    /// The way from the last mark into the library, under the thumb that made the mark.
    private var importButton: some View {
        Button(action: start) {
            // Without a number when the picks were all imported before and the sheet has to ask about them.
            Text(importCount > 0 ? "Import \(importCount)" : "Import")
                .font(.headline).monospacedDigit().contentTransition(.numericText())
                .foregroundStyle(.white)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 20)
                .frame(minHeight: 56)
                .contentShape(.capsule)
                .glassEffect(.regular.tint(.louppeFilledAccent).interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("import picks")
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
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(imported) imported. Add to album")
        .accessibilityIdentifier("imported picks")
    }
}

/// "7 / 20", in red once a carousel is full.
struct PickCount: View {
    let count: Int
    var isPost = true

    var body: some View {
        Text(isPost ? "\(Text("\(count)").foregroundStyle(count > Carousel.limit ? Color.no : .primary)) \(Text("/ \(Carousel.limit)").fontWeight(.regular))" : "\(count)")
            .monospacedDigit()
            .contentTransition(.numericText())
            .fixedSize()
    }
}
