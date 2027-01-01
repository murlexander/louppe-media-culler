import SwiftUI

/// What just happened, said for a moment where the screen has its title, so that no photo is covered.
struct NoticeText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .lineLimit(3).minimumScaleFactor(0.7)
            .contentTransition(.opacity)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .allowsHitTesting(false)
            .accessibilityIdentifier("notice")
    }
}

extension View {
    /// Says it, and takes it away after the time it takes to read: 4 seconds for a few words.
    func says(_ notice: Binding<String?>) -> some View {
        task(id: notice.wrappedValue) {
            guard let text = notice.wrappedValue else { return }
            AccessibilityNotification.Announcement(text).post()
            try? await Task.sleep(for: .seconds(max(4, Double(text.count) / 9)))
            if !Task.isCancelled { notice.wrappedValue = nil }
        }
    }
}

extension LouppeModel {
    /// A failed save is told until it is mended.
    func telling(_ notice: String?) -> String? { notice ?? (isUnsaved ? "Not saved yet. Trying again." : nil) }
}

extension Decisions {
    static func cleared(_ count: Int) -> String { "Cleared \(count == 1 ? "1 mark" : "\(count) marks")" }
}

extension Decisions.Undone {
    var text: String {
        let items = CardWords.count(ids.count)
        return switch act {
        case .yes: "Undid Yes on \(items)"
        case .no: "Undid No on \(items)"
        case .clear: "Put back the \(ids.count == 1 ? "mark" : "marks") on \(items)"
        case .split: "Undid the split"
        case .join: "Undid the join"
        }
    }
}
