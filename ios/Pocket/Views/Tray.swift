import SwiftUI

enum Carousel { static let limit = 20 }

/// The post so far, within reach of the thumb.
struct Tray: View {
    let picks: [String]
    let canUndo: Bool
    /// Photos on a card are imported, so no carousel limits them.
    var isImport = false
    let undo: () -> Void
    let open: () -> Void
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
                if picks.isEmpty {
                    Text(textSize.isAccessibilitySize ? "Hold a photo, slide up to pick it" : "Hold a photo to see it large. Slide up to pick it.")
                        .font(.subheadline.weight(.medium))
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .glassEffect(in: .rect(cornerRadius: 28))
                } else {
                    Button(action: open) { strip }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isImport ? "Import, \(picks.count) picks" : "Post, \(picks.count) of \(Carousel.limit) picks")
                        .accessibilityIdentifier("post")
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
            PickCount(count: picks.count, isPost: !isImport).font(.headline)
        }
        .padding(.leading, 14).padding(.trailing, 18)
        .frame(minHeight: 56)
        .contentShape(.capsule)
        .glassEffect(.regular.interactive(), in: .capsule)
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
