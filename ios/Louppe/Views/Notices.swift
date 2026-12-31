import SwiftUI

/// One line that says what just happened, for a moment. A failed save stays until it is mended.
struct Notices: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var text: String?

    var body: some View {
        VStack(spacing: 6) {
            if model.isUnsaved { line("Not saved yet. Trying again.", "exclamationmark.triangle") }
            if let text {
                line(text, nil)
                    .task(id: text) {
                        AccessibilityNotification.Announcement(text).post()
                        // Time to read it: 4 seconds for a few words, 8 for what became of deleted photos.
                        try? await Task.sleep(for: .seconds(max(4, Double(text.count) / 9)))
                        if !Task.isCancelled { self.text = nil }
                    }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25), value: text)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25), value: model.isUnsaved)
        .padding(.horizontal, 16)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .allowsHitTesting(false)
    }

    private func line(_ text: String, _ symbol: String?) -> some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol) }
            // One line gives way to the next inside the same glass.
            Text(text).contentTransition(.opacity)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.primary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .accessibilityIdentifier("notice")
        .transition(.opacity)
    }
}

extension Decisions {
    static func cleared(_ count: Int) -> String { "Cleared \(count == 1 ? "1 mark" : "\(count) marks")" }
}

extension Decisions.Undone {
    func text(videos: Set<String>) -> String {
        let photos = CardWords.count(ids, videos: videos)
        return switch act {
        case .yes: "Undid Yes on \(photos)"
        case .no: "Undid No on \(photos)"
        case .clear: "Put back the \(ids.count == 1 ? "mark" : "marks") on \(photos)"
        case .order: "Put back the order"
        case .split: "Undid the split"
        case .join: "Undid the join"
        }
    }
}
