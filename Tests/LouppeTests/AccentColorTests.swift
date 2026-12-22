import AppKit
import SwiftUI
import XCTest
@testable import Louppe

/// Pure derivation of a custom accent's appearance variants.
final class AccentDerivationTests: XCTestCase {
    private let white = AccentDerivation.lightBackground
    private let dark = AccentDerivation.darkBackground

    private let picks: [(name: String, color: AccentRGB)] = [
        ("teal", AccentRGB(0x1F8A8A)), ("mustard", AccentRGB(0xE0B000)), ("yellow", AccentRGB(0xFFFF00)),
        ("cyan", AccentRGB(0x00FFFF)), ("red", AccentRGB(0xFF3B30)), ("blue", AccentRGB(0x007AFF)),
        ("orange", AccentRGB(0xFF9500)), ("green", AccentRGB(0x34C759)), ("navy", AccentRGB(0x000080)),
        ("pastel pink", AccentRGB(0xF6C6D8)), ("white", AccentRGB(0xFFFFFF)), ("near-white", AccentRGB(0xF8F4EE)),
        ("black", AccentRGB(0x000000)), ("near-black", AccentRGB(0x0A0A12)), ("grey", AccentRGB(0x808080)),
        ("almost Louppe purple", AccentRGB(0x9853A7)),
    ]

    /// The named picks plus a sweep of hue, lightness and chroma.
    private var samples: [(name: String, color: AccentRGB)] {
        var samples = picks
        for hue in stride(from: 0.0, to: 360, by: 15) {
            for lightness in [0.15, 0.45, 0.6, 0.8, 0.97] {
                for chroma in [0.03, 0.1, 0.3] {
                    let color = AccentDerivation.OKLCH(lightness: lightness, chroma: chroma, hue: hue * .pi / 180).rgb
                    samples.append(("h\(Int(hue)) l\(lightness) c\(chroma) #\(color.hex)", color))
                }
            }
        }
        return samples
    }

    func testLouppePurpleKeepsItsHandTunedVariants() {
        let palette = AccentPalette(choice: AccentRGB(0x9853A6))
        XCTAssertTrue(palette.isDefault)
        XCTAssertEqual(palette, .louppe)
        XCTAssertEqual(AccentPalette.Variant.allCases.map { palette.accent($0).hex },
                       ["9853A6", "B980C6", "794087", "CE99DA"])
        XCTAssertEqual(AccentPalette.Variant.allCases.map { palette.filled($0).hex },
                       ["9853A6", "794087", "794087", "794087"])
        // The derivation's targets are the ratios this palette reaches.
        XCTAssertGreaterThanOrEqual(palette.light.contrast(with: white), AccentDerivation.lightContrast)
        XCTAssertGreaterThanOrEqual(palette.dark.contrast(with: dark), AccentDerivation.darkContrast)
        XCTAssertGreaterThanOrEqual(palette.highContrastLight.contrast(with: white), AccentDerivation.highContrast)
        XCTAssertGreaterThanOrEqual(palette.highContrastDark.contrast(with: dark), AccentDerivation.highContrast)
    }

    func testCustomAccentsReachTheirContrastTargetsInEveryAppearance() {
        for (name, color) in samples {
            let palette = AccentPalette(choice: color)
            guard !palette.isDefault else { continue }
            XCTAssertGreaterThanOrEqual(palette.light.contrast(with: white), AccentDerivation.lightContrast, name)
            XCTAssertGreaterThanOrEqual(palette.dark.contrast(with: dark), AccentDerivation.darkContrast, name)
            XCTAssertGreaterThanOrEqual(palette.highContrastLight.contrast(with: white), AccentDerivation.highContrast, name)
            XCTAssertGreaterThanOrEqual(palette.highContrastDark.contrast(with: dark), AccentDerivation.highContrast, name)
            // Increase Contrast never weakens a variant.
            XCTAssertGreaterThanOrEqual(palette.highContrastLight.contrast(with: white),
                                        palette.light.contrast(with: white), name)
            XCTAssertGreaterThanOrEqual(palette.highContrastDark.contrast(with: dark),
                                        palette.dark.contrast(with: dark), name)
        }
    }

    func testWhiteInkStaysReadableOnFilledControls() {
        for (name, color) in samples {
            let palette = AccentPalette(choice: color)
            for variant in AccentPalette.Variant.allCases {
                XCTAssertGreaterThanOrEqual(palette.filled(variant).contrast(with: AccentRGB(0xFFFFFF)), 4.5,
                                            "\(name) \(variant)")
            }
        }
    }

    /// Near-white, near-black and grey picks must still read as an accent:
    /// not as text, not as the neutral inactive selection, and a dark-mode
    /// fill must not sink into the dark background.
    func testEveryChoiceStaysVisibleAsAnAccent() {
        let purpleFillOnDark = AccentPalette.louppe.filled(.dark).contrast(with: dark)
        for (name, color) in samples {
            let palette = AccentPalette(choice: color)
            guard !palette.isDefault else { continue }
            for variant in AccentPalette.Variant.allCases {
                XCTAssertGreaterThanOrEqual(AccentDerivation.OKLCH(palette.accent(variant)).chroma, 0.04,
                                            "\(name) \(variant) reads as grey")
            }
            // One 8-bit step of slack around each lightness limit.
            XCTAssertLessThanOrEqual(palette.highContrastLight.contrast(with: white), AccentDerivation.highContrast + 0.2,
                                     "\(name) is darker than Increase Contrast needs")
            XCTAssertGreaterThanOrEqual(palette.filled(.dark).contrast(with: dark), purpleFillOnDark - 0.1,
                                        "\(name) fill sinks into the dark background")
            XCTAssertLessThanOrEqual(AccentDerivation.OKLCH(palette.dark).lightness,
                                     AccentDerivation.maximumDarkLightness + 0.01, "\(name) reads as white text")
        }
    }

    func testReadableChoicesAreKeptAsPicked() {
        // Already 5:1 or better on its background: the pick is the variant.
        for hex: UInt32 in [0xE0B000, 0xFF9500, 0x34C759, 0xB980C6] {
            XCTAssertEqual(AccentPalette(choice: AccentRGB(hex)).dark, AccentRGB(hex), String(hex, radix: 16))
        }
        for hex: UInt32 in [0x1A7373, 0x7A4FBF, 0xB3261E] {
            XCTAssertEqual(AccentPalette(choice: AccentRGB(hex)).light, AccentRGB(hex), String(hex, radix: 16))
        }
    }

    func testBrightChoicesAreDarkenedOnLightAndKeepTheirHue() {
        for (name, color) in picks where ["teal", "mustard", "yellow", "cyan", "orange", "green"].contains(name) {
            let palette = AccentPalette(choice: color)
            let picked = AccentDerivation.OKLCH(color)
            XCTAssertLessThan(palette.light.luminance, color.luminance, "\(name) must darken on white")
            for variant in AccentPalette.Variant.allCases {
                let derived = AccentDerivation.OKLCH(palette.accent(variant))
                let turn = abs(atan2(sin(derived.hue - picked.hue), cos(derived.hue - picked.hue))) * 180 / .pi
                // 8-bit rounding moves the hue of a dark, saturated color a little.
                XCTAssertLessThan(turn, 4, "\(name) \(variant) changed hue")
            }
        }
    }

    func testColorlessChoicesTakeLouppesHue() {
        let purple = AccentDerivation.OKLCH(AccentPalette.louppe.choice).hue
        for hex: UInt32 in [0xFFFFFF, 0x000000, 0x808080] {
            let hue = AccentDerivation.OKLCH(AccentPalette(choice: AccentRGB(hex)).light).hue
            XCTAssertEqual(atan2(sin(hue - purple), cos(hue - purple)) * 180 / .pi, 0, accuracy: 4)
        }
    }

    func testComponentsRejectMalformedValues() {
        XCTAssertEqual(AccentRGB(components: [0.5, 0.25, 1]), AccentRGB(red: 0.5, green: 0.25, blue: 1))
        XCTAssertNil(AccentRGB(components: []))
        XCTAssertNil(AccentRGB(components: [0.1, 0.2]))
        XCTAssertNil(AccentRGB(components: [0.1, 0.2, 0.3, 1]))
        XCTAssertNil(AccentRGB(components: [0.1, 0.2, 1.5]))
        XCTAssertNil(AccentRGB(components: [-0.1, 0.2, 0.3]))
        XCTAssertNil(AccentRGB(components: [0.1, .nan, 0.3]))
        XCTAssertEqual(AccentRGB(0x1F8A8A).hex, "1F8A8A")
    }
}

/// The stored choice, and the repaint when it changes.
@MainActor
final class AccentStoreTests: XCTestCase {
    private let teal = AccentRGB(0x1F8A8A)

    func testChoicePersistsAsComponentsAndResetClearsIt() throws {
        let (defaults, suite) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LouppeAccentStore(defaults: defaults)
        XCTAssertTrue(store.palette.isDefault)
        XCTAssertNil(defaults.object(forKey: LouppeAccentStore.preferenceKey))

        store.choose(teal)
        XCTAssertEqual(store.palette, AccentPalette(choice: teal))
        let saved = try XCTUnwrap(defaults.array(forKey: LouppeAccentStore.preferenceKey) as? [Double])
        XCTAssertEqual(saved, teal.components)
        XCTAssertEqual(LouppeAccentStore(defaults: defaults).palette.choice, teal, "The next launch reads it back")

        store.choose(AccentPalette.louppe.choice)
        XCTAssertTrue(store.palette.isDefault)
        XCTAssertNil(defaults.object(forKey: LouppeAccentStore.preferenceKey))
        XCTAssertTrue(LouppeAccentStore(defaults: defaults).palette.isDefault)
    }

    func testMalformedPreferenceMeansLouppePurple() throws {
        let (defaults, suite) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let malformed: [Any] = ["1F8A8A", [0.1, 0.2], [0.1, 0.2, 0.3, 1.0], [0.1, 0.2, 7.0], ["a", "b", "c"], 12, Data([1, 2, 3])]
        for value in malformed {
            defaults.set(value, forKey: LouppeAccentStore.preferenceKey)
            XCTAssertEqual(LouppeAccentStore(defaults: defaults).palette, .louppe, "\(value)")
        }
    }

    func testAppKitColorsResolveTheCurrentChoicePerAppearance() throws {
        let (defaults, suite) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LouppeAccentStore(defaults: defaults)
        store.choose(teal)
        let palette = store.palette
        // AppKit vends the Increase Contrast appearances only while that
        // setting is on, so this covers the two it always resolves.
        let names: [(NSAppearance.Name, AccentPalette.Variant)] = [(.aqua, .light), (.darkAqua, .dark)]
        for (name, variant) in names {
            var accent: AccentRGB?
            var filled: AccentRGB?
            try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                accent = AccentRGB(store.colors.accent)?.quantized
                filled = AccentRGB(store.colors.filled)?.quantized
            }
            XCTAssertEqual(accent, palette.accent(variant), name.rawValue)
            XCTAssertEqual(filled, palette.filled(variant), name.rawValue)
        }
    }

    /// Custom accents against the window background this macOS really draws.
    func testCustomAccentsMeetTextContrastOnTheSystemWindowBackground() throws {
        _ = NSApplication.shared
        for hex: UInt32 in [0x1F8A8A, 0xE0B000, 0x00FFFF, 0xFFFFFF, 0x000000, 0x808080, 0xFF3B30] {
            let palette = AccentPalette(choice: AccentRGB(hex))
            for (name, variant) in [(NSAppearance.Name.aqua, AccentPalette.Variant.light), (.darkAqua, .dark)] {
                var background: AccentRGB?
                try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                    background = AccentRGB(NSColor.windowBackgroundColor)
                }
                XCTAssertGreaterThanOrEqual(palette.accent(variant).contrast(with: try XCTUnwrap(background)), 4.5,
                                            "\(String(hex, radix: 16)) \(name.rawValue)")
            }
        }
    }

    /// One change repaints SwiftUI views that read the accent, views that
    /// only inherit it as their tint, and the filled accent, with no relaunch.
    func testChangingTheChoiceRepaintsMountedViewsInLightAndDark() async throws {
        let shared = LouppeAccentStore.shared
        let original = shared.palette
        defer { shared.show(original) }
        shared.show(.louppe)
        for (name, variant) in [(NSAppearance.Name.aqua, AccentPalette.Variant.light), (.darkAqua, .dark)] {
            let host = NSHostingView(rootView: AccentProbe())
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 120, height: 40),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: name)
            window.contentView = host
            window.orderBack(nil)
            defer { window.close() }

            func expected(_ palette: AccentPalette) async throws -> [AccentRGB] {
                try await rendered([palette.accent(variant), palette.accent(variant), palette.filled(variant)],
                                   appearance: name)
            }
            let custom = AccentPalette(choice: teal)
            let purple = try await expected(.louppe)
            let derivedTeal = try await expected(custom)
            XCTAssertNotEqual(purple, derivedTeal)

            try await settle(host)
            XCTAssertEqual(try swatches(host), purple, name.rawValue)

            shared.show(custom)
            try await settle(host)
            XCTAssertEqual(try swatches(host), derivedTeal, "\(name.rawValue) after choosing teal")

            shared.show(.louppe)
            try await settle(host)
            XCTAssertEqual(try swatches(host), purple, "\(name.rawValue) after reset")
        }
    }

    /// Native controls that take their fill from the tint (a prominent
    /// button, a checkbox, a slider) follow the change in a key window too.
    func testNativeTintedControlsRepaintInAKeyWindow() async throws {
        _ = NSApplication.shared
        let shared = LouppeAccentStore.shared
        let original = shared.palette
        defer { shared.show(original) }
        shared.show(.louppe)
        let host = NSHostingView(rootView: NativeControls())
        let window = KeyLookingWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 320, height: 160),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        /// Saturated pixels by hue: Louppe purple near 290°, teal near 180°.
        func ink() async throws -> (purple: Int, teal: Int) {
            try await settle(host)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            var purple = 0, teal = 0
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          color.saturationComponent > 0.25 else { continue }
                    let hue = color.hueComponent * 360
                    if (270...330).contains(hue) { purple += 1 }
                    if (160...200).contains(hue) { teal += 1 }
                }
            }
            return (purple, teal)
        }
        let before = try await ink()
        // The exact area depends on the macOS version (3,414 on 27.0).
        XCTAssertGreaterThan(before.purple, 2_000, "Button, checkbox and slider fills")
        XCTAssertEqual(before.teal, 0)

        shared.show(AccentPalette(choice: teal))
        let custom = try await ink()
        XCTAssertEqual(custom.purple, 0, "No control keeps the previous accent")
        XCTAssertGreaterThan(custom.teal, 2_000)

        shared.show(.louppe)
        let after = try await ink()
        XCTAssertEqual(after.purple, before.purple)
        XCTAssertEqual(after.teal, 0)
    }

    /// AppKit tints the Folders outline's icons with the packaged purple by
    /// itself; a custom accent must reach them without losing the tree's state.
    func testFolderIconsFollowACustomAccent() async throws {
        _ = NSApplication.shared
        let shared = LouppeAccentStore.shared
        let original = shared.palette
        defer { shared.show(original) }
        shared.show(.louppe)
        let index = ArchiveFolderIndex(root: URL(fileURLWithPath: "/disposable-accent-outline"), directories: [
            .init(id: "", parentID: nil, name: "Fixture", identity: nil),
            .init(id: "A", parentID: "", name: "A", identity: nil),
            .init(id: "A/Nested", parentID: "A", name: "Nested", identity: nil),
        ], items: [])
        let host = NSHostingView(rootView: ArchiveFoldersView(
            index: index, selectedFolderID: "A/Nested", expandedFolderIDs: ["", "A"], includesDescendants: true,
            onSelect: { _ in }, onExpansionChange: { _ in }, onIncludesDescendantsChange: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 220, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await settle(host)
        let outline = try XCTUnwrap(descendants(host).compactMap { $0 as? NSOutlineView }.first)
        // An inactive window draws no tint, so read what each row was given.
        func tint() throws -> NSColor? {
            let item = try XCTUnwrap(outline.item(atRow: 0))
            return outline.delegate?.outlineView?(outline, tintConfigurationForItem: item)?.baseTintColor
        }
        XCTAssertNil(try tint(), "Louppe purple is the packaged accent, or the user's system accent")
        let row = outline.selectedRow
        XCTAssertGreaterThanOrEqual(row, 0)

        shared.show(AccentPalette(choice: teal))
        try await settle(host)
        XCTAssertEqual(try tint(), shared.colors.accent)
        XCTAssertEqual(outline.numberOfRows, 3, "Expansion survives the repaint")
        XCTAssertEqual(outline.selectedRow, row)

        shared.show(.louppe)
        try await settle(host)
        XCTAssertNil(try tint())
    }

    /// The Settings row through its rendered controls: a swatch chooses its
    /// preset, the color well takes any color, and the purple swatch resets.
    func testSettingsRowChoosesPresetsCustomColorsAndResets() async throws {
        let (defaults, suite) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LouppeAccentStore(defaults: defaults)
        let host = NSHostingView(rootView: LouppeSettingsForm { AppearanceSettingsView(accent: store) }
            .environment(\.layoutDirection, .leftToRight))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 520, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // App-local key status routes native clicks without activating the app.
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }
        try await settle(host)

        let well = try XCTUnwrap(descendants(host).compactMap { $0 as? NSColorWell }.first, "Native color well")
        XCTAssertEqual(AccentRGB(well.color)?.quantized, AccentPalette.louppe.choice)
        // SwiftUI draws the swatches without NSButtons: they end one spacing before the well.
        let wellFrame = host.convert(well.bounds, from: well)
        let presets = AccentPalette.Preset.allCases
        func swatch(_ preset: AccentPalette.Preset) throws -> NSPoint {
            let index = try XCTUnwrap(presets.firstIndex(of: preset))
            let fromWell = CGFloat(presets.count - index) - 0.5
            return host.convert(NSPoint(
                x: wellFrame.minX - AppearanceSettingsView.wellSpacing - fromWell * AppearanceSettingsView.swatchTarget,
                y: wellFrame.midY), to: nil)
        }

        for preset in [AccentPalette.Preset.pink, .teal, .blue] {
            try click(try swatch(preset), in: window)
            try await settle(host)
            XCTAssertEqual(store.palette.choice, preset.color, "\(preset)")
            XCTAssertEqual(defaults.array(forKey: LouppeAccentStore.preferenceKey) as? [Double], preset.color.components)
        }

        let custom = AccentRGB(0xE0B000)
        well.color = NSColor(custom)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(well.action), to: well.target, from: well))
        try await settle(host)
        XCTAssertEqual(store.palette.choice, custom)
        XCTAssertEqual(defaults.array(forKey: LouppeAccentStore.preferenceKey) as? [Double], custom.components)

        try click(try swatch(.louppe), in: window)
        try await settle(host)
        XCTAssertTrue(store.palette.isDefault, "The purple swatch is the reset")
        XCTAssertNil(defaults.object(forKey: LouppeAccentStore.preferenceKey))
        let restored = try XCTUnwrap(descendants(host).compactMap { $0 as? NSColorWell }.first)
        XCTAssertEqual(AccentRGB(restored.color)?.quantized, AccentPalette.louppe.choice)
    }

    func testPresetsStartWithLouppePurpleAndHaveDistinctNames() {
        let presets = AccentPalette.Preset.allCases
        XCTAssertEqual(presets.first?.color, AccentPalette.louppe.choice)
        XCTAssertEqual(Set(presets.map(\.color)).count, presets.count)
        XCTAssertEqual(Set(presets.map(\.title)).count, presets.count)
        // Green and red mean Yes and No.
        for preset in presets {
            let hue = NSColor(preset.color).hueComponent * 360
            XCTAssertFalse((90...165).contains(hue) || hue < 15 || hue > 345, "\(preset)")
        }
        // The white dot on the chosen swatch is a non-text mark.
        for preset in presets {
            XCTAssertGreaterThanOrEqual(preset.color.contrast(with: AccentRGB(0xFFFFFF)), 3, "\(preset)")
        }
    }

    private func click(_ point: NSPoint, in window: NSWindow) throws {
        let time = ProcessInfo.processInfo.systemUptime
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
            modifierFlags: [], timestamp: time, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point,
            modifierFlags: [], timestamp: time + 0.01, windowNumber: window.windowNumber,
            context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        // Queue the release first: a native control may track synchronously.
        NSApp.postEvent(up, atStart: true)
        window.sendEvent(down)
        if let queued = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            window.sendEvent(queued)
        }
    }

    /// The given colors as this rendering path draws them (it color-manages).
    private func rendered(_ colors: [AccentRGB], appearance: NSAppearance.Name) async throws -> [AccentRGB] {
        let host = NSHostingView(rootView: HStack(spacing: 0) {
            ForEach(Array(colors.enumerated()), id: \.offset) { Color(nsColor: NSColor($0.element)) }
        })
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 120, height: 40),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await settle(host)
        return try swatches(host)
    }

    /// Draws controls as in a key window without taking focus.
    private final class KeyLookingWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    private struct NativeControls: View {
        var body: some View {
            VStack(spacing: 12) {
                SheetPrimaryButton("Review Rename", runsOnReturn: false) {}
                Toggle("Date taken", isOn: .constant(true)).toggleStyle(LouppeToggleStyle(.checkbox))
                Slider(value: .constant(0.5))
            }
            .padding(20)
            .tint(Color.louppeAccent)
            // As in a key window; the offscreen one never becomes key.
            .environment(\.appearsActive, true)
        }
    }

    private struct AccentProbe: View {
        var body: some View {
            HStack(spacing: 0) {
                Color.louppeAccent
                InheritedTint()
                Color.louppeFilledAccent
            }
            .tint(Color.louppeAccent)
        }
    }

    /// Reads no accent itself: it changes only if its parent's tint does.
    private struct InheritedTint: View {
        var body: some View { Rectangle().fill(.tint) }
    }

    /// The centre pixel of each third of the probe.
    private func swatches(_ host: NSView) throws -> [AccentRGB] {
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try (0..<3).map { index in
            let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide * (2 * index + 1) / 6, y: bitmap.pixelsHigh / 2))
            return try XCTUnwrap(AccentRGB(color)).quantized
        }
    }

    private func isolatedDefaults() throws -> (UserDefaults, String) {
        let suite = "AccentStoreTests.\(UUID())"
        return (try XCTUnwrap(UserDefaults(suiteName: suite)), suite)
    }

    private func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
