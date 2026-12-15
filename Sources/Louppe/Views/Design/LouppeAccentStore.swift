import AppKit
import Observation
import os

/// The one owner of the accent choice. `Color.louppeAccent`, its filled
/// counterpart and the `NSColor` accessors all read `shared`, so a SwiftUI
/// body that uses the accent re-runs when the choice changes, and AppKit
/// drawing code that asks for the accent while it draws gets the current one.
/// Nothing else observes the preference.
final class LouppeAccentStore: Observable, Sendable {
    static let shared = LouppeAccentStore()
    /// Three sRGB components, 0...1. Absent or malformed means Louppe purple.
    static let preferenceKey = "appearance.accent"

    struct Colors: Sendable {
        let accent: NSColor
        let filled: NSColor

        init(_ palette: AccentPalette) {
            accent = palette.dynamicColor(named: "LouppeAccent", filled: false)
            filled = palette.dynamicColor(named: "LouppeFilledAccent", filled: true)
        }
    }

    private struct State: Sendable {
        var palette: AccentPalette
        var colors: Colors
    }

    /// `UserDefaults` is thread-safe; AppKit doesn't declare it `Sendable`.
    nonisolated(unsafe) private let defaults: UserDefaults
    private let registrar = ObservationRegistrar()
    private let state: OSAllocatedUnfairLock<State>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = (defaults.array(forKey: Self.preferenceKey) as? [Double]).flatMap(AccentRGB.init(components:))
        let palette = AccentPalette(choice: stored ?? AccentPalette.louppe.choice)
        state = OSAllocatedUnfairLock(initialState: State(palette: palette, colors: Colors(palette)))
    }

    var palette: AccentPalette {
        registrar.access(self, keyPath: \.palette)
        return state.withLock { $0.palette }
    }

    var colors: Colors {
        registrar.access(self, keyPath: \.palette)
        return state.withLock { $0.colors }
    }

    /// Saves the choice and repaints. Louppe purple clears the preference.
    @MainActor
    func choose(_ choice: AccentRGB) {
        let palette = AccentPalette(choice: choice)
        if palette.isDefault {
            defaults.removeObject(forKey: Self.preferenceKey)
        } else {
            defaults.set(palette.choice.components, forKey: Self.preferenceKey)
        }
        show(palette)
    }

    @MainActor
    func reset() {
        choose(AccentPalette.louppe.choice)
    }

    /// Repaints without saving; captures and tests call it directly.
    @MainActor
    func show(_ palette: AccentPalette) {
        guard palette != self.palette else { return }
        registrar.withMutation(of: self, keyPath: \.palette) {
            state.withLock { $0 = State(palette: palette, colors: Colors(palette)) }
        }
    }
}
