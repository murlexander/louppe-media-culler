import AppKit
import SwiftUI

/// Colors of a collection's tiles under one appearance, and its pictures.
@MainActor
struct MediaTileLook {
    let pictures: MediaTilePictures
    let currentInk, selectedInk, placeholder, caption: CGColor
    /// A selected (not current) outline is dashed.
    let dashesSelection: Bool
    /// A stored `EnvironmentValues` doesn't keep this.
    let isEnabled: Bool
    let isActive: Bool
    private let environment: EnvironmentValues

    init(_ environment: EnvironmentValues, pictures: MediaTilePictures) {
        func resolved(_ color: Color) -> CGColor { color.resolve(in: environment).cgColor }
        self.pictures = pictures
        func ink(isCurrent: Bool) -> CGColor {
            resolved(ReviewTileSelectionOutline.color(
                isCurrent: isCurrent, isSelected: true, isActive: environment.appearsActive,
                differentiates: environment.accessibilityDifferentiateWithoutColor, contrast: environment.colorSchemeContrast))
        }
        currentInk = ink(isCurrent: true)
        selectedInk = ink(isCurrent: false)
        placeholder = resolved(Color(nsColor: .quaternaryLabelColor))
        caption = resolved(.secondary)
        dashesSelection = environment.accessibilityDifferentiateWithoutColor
        isEnabled = environment.isEnabled
        isActive = environment.appearsActive
        self.environment = environment
    }

    /// Content for a hosting view inside the collection. It gets the app's
    /// presentation values, not the outer host's private accessibility context:
    /// each hosting view owns its accessibility tree and reads the system's
    /// accessibility preferences from its window.
    func hosted(_ content: some View) -> AnyView {
        AnyView(content
            .environment(\.locale, environment.locale)
            .environment(\.layoutDirection, environment.layoutDirection)
            .environment(\.displayScale, environment.displayScale)
            .environment(\.dynamicTypeSize, environment.dynamicTypeSize)
            .environment(\.colorScheme, environment.colorScheme)
            .environment(\.font, environment.font)
            .environment(\.isEnabled, isEnabled)
            .environment(\.mediaReadAccess, environment.mediaReadAccess)
            .environment(\.accessibilityEnabled, true)
            .tint(Color.louppeAccent))
    }

    /// Whether tiles have to be drawn again.
    func differs(from other: MediaTileLook) -> Bool {
        pictures !== other.pictures || currentInk != other.currentInk || selectedInk != other.selectedInk
            || dashesSelection != other.dashesSelection || isEnabled != other.isEnabled
    }
}
