import SwiftUI

/// For every window. Media timelines and shortcut keys stay left to right.
struct LocalizedInterfaceModifier: ViewModifier {
    var language: String = L10n.language

    func body(content: Content) -> some View {
        content
            .environment(\.locale, Locale(identifier: language))
            .environment(\.layoutDirection, language == "ar" ? .rightToLeft : .leftToRight)
    }
}

extension View {
    func localizedInterface(language: String = L10n.language) -> some View {
        modifier(LocalizedInterfaceModifier(language: language))
    }
}
