import SwiftUI

/// Read-only keyboard hints shared by the palette and Help.
struct ShortcutHint: View {
    let keys: String
    let textStyle: Font.TextStyle

    var body: some View {
        // Isolate each alternative so even right-to-left key labels stay in order.
        let chords = keys.components(separatedBy: " / ")
            .map { "\u{2066}\($0)\u{2069}" }
            .joined(separator: " / ")
        Text(verbatim: "\u{2066}\(chords)\u{2069}")
            .font(.system(textStyle, design: .monospaced))
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityLabel(Text(verbatim: keys))
    }
}
