import AppKit
import SwiftUI
import XCTest
@testable import Louppe

@MainActor
final class ToolbarPopoverTests: XCTestCase {
    func testPopoversKeepTheirSizingAndScrollingInBothDirectionsWithoutEditingState() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let suite = "ToolbarPopoverTests.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = SessionStore(reviewDefaults: defaults)
            store.filter.searchText = "keep this query"
            store.sort.key = .name
            store.sort.ascending = false
            let filter = store.filter
            let sort = store.sort

            let filterHost = NSHostingView(rootView: FilterView(store: store)
                .environment(\.layoutDirection, direction))
            let filterWindow = mount(filterHost)
            defer { filterWindow.close() }
            XCTAssertEqual(filterHost.fittingSize.width, 340, accuracy: 0.1)
            XCTAssertEqual(filterHost.fittingSize.height, 560, accuracy: 0.1)
            XCTAssertEqual(descendants(filterHost).filter { $0 is NSScrollView }.count, 1)

            let sortHost = NSHostingView(rootView: SortView(store: store)
                .environment(\.layoutDirection, direction))
            let sortWindow = mount(sortHost)
            defer { sortWindow.close() }
            XCTAssertEqual(sortHost.fittingSize.width, 340, accuracy: 0.1)
            XCTAssertLessThan(sortHost.fittingSize.height, 560, "Sort must fit its compact content")
            XCTAssertFalse(descendants(sortHost).contains { $0 is NSScrollView })
            XCTAssertEqual(store.filter, filter)
            XCTAssertEqual(store.sort, sort)
        }
    }

    /// F4: the search field, Decision control and every divider end on the
    /// popover's 14-point content edge; the scroller uses the margin outside.
    /// Collapsed, Filter fits without scrolling: an always-shown scroller is
    /// hidden then and must not take the margin's 14 points into the rows.
    func testFilterRowsAndDividersEndOnOneContentEdgeInBothDirections() throws {
        _ = NSApplication.shared
        for style in [NSScroller.Style.overlay, .legacy] {
            let restore = overridePreferredScrollerStyle(style)
            defer { restore() }
            for (direction, appearance) in Self.directionsAndAppearances {
                let suite = "ToolbarPopoverTests.Edges.\(UUID())"
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let store = SessionStore(reviewDefaults: defaults)
                let host = NSHostingView(rootView: FilterView(store: store)
                    .environment(\.layoutDirection, direction))
                host.appearance = NSAppearance(named: appearance)
                let window = mountUnfocused(host)
                defer { window.close() }
                let label = "\(style == .legacy ? "legacy" : "overlay"), \(direction), \(appearance.rawValue)"
                let margin = CompactToolbarPopoverMetrics.margin
                let width = host.bounds.width
                XCTAssertEqual(width, 340, accuracy: 0.1)
                let content = (margin, width - margin)

                func frame(of view: NSView) -> NSRect { view.convert(view.bounds, to: host) }
                let decision = try XCTUnwrap(descendants(host).compactMap { $0 as? NSSegmentedControl }.first)
                if #available(macOS 26.0, *) {
                    XCTAssertEqual(frame(of: decision).minX, content.0, accuracy: 0.5, label)
                    XCTAssertEqual(frame(of: decision).maxX, content.1, accuracy: 0.5, label)
                } else {
                    // Before flexible button sizing, the fitted control stays leading.
                    let leading = direction == .leftToRight ? frame(of: decision).minX : width - frame(of: decision).maxX
                    XCTAssertEqual(leading, margin, accuracy: 0.5, label)
                }
                let search = try XCTUnwrap(descendants(host).compactMap { $0 as? NSSearchField }.first)
                // The macOS 26 bezel strokes 1 point outside the field's frame.
                let bezel: CGFloat = if #available(macOS 26.0, *) { 1 } else { 0 }
                XCTAssertEqual(frame(of: search).minX - bezel, content.0, accuracy: 0.5, label)
                XCTAssertEqual(frame(of: search).maxX + bezel, content.1, accuracy: 0.5, label)

                let lines = try horizontalLines(in: host)
                XCTAssertGreaterThanOrEqual(lines.count, 6, "Top, bottom and section dividers: \(label)")
                for line in lines {
                    XCTAssertEqual(line.minX, content.0, accuracy: 1, "Divider at y \(line.y), \(label)")
                    XCTAssertEqual(line.maxX, content.1, accuracy: 1, "Divider at y \(line.y), \(label)")
                }

                // Sort shares the scaffold: its menus and dividers end on the same edge.
                let sortHost = NSHostingView(rootView: SortView(store: store)
                    .environment(\.layoutDirection, direction))
                sortHost.appearance = NSAppearance(named: appearance)
                let sortWindow = mountUnfocused(sortHost)
                defer { sortWindow.close() }
                let menus = descendants(sortHost).compactMap { $0 as? NSPopUpButton }
                XCTAssertEqual(menus.count, 2)
                for menu in menus {
                    // AppKit aligns controls by their alignment rect, not their frame.
                    let menuFrame = menu.superview!.convert(menu.alignmentRect(forFrame: menu.frame), to: sortHost)
                    let trailing = direction == .leftToRight ? menuFrame.maxX : width - menuFrame.minX
                    XCTAssertEqual(trailing, content.1, accuracy: 0.5, "Sort menu, \(label)")
                }
                let sortLines = try horizontalLines(in: sortHost)
                XCTAssertEqual(sortLines.count, 2, label)
                for line in sortLines {
                    XCTAssertEqual(line.minX, content.0, accuracy: 1, "Sort divider, \(label)")
                    XCTAssertEqual(line.maxX, content.1, accuracy: 1, "Sort divider, \(label)")
                }
            }
        }
    }

    /// S1: the native scroller stays on the physical right in both layout
    /// directions, fits the 14-point margin, and never moves the rows' edge,
    /// with overlay and always-shown (legacy) scrollers.
    func testPopoverScrollerFitsThePhysicalRightMarginInBothDirectionsAndStyles() throws {
        _ = NSApplication.shared
        for style in [NSScroller.Style.overlay, .legacy] {
            // System Settings › Show scroll bars, without touching preferences:
            // AppKit caches the system style, so answer it for this test only.
            let restore = overridePreferredScrollerStyle(style)
            defer { restore() }
            XCTAssertEqual(NSScroller.preferredScrollerStyle, style)
            for (direction, appearance) in Self.directionsAndAppearances {
                let host = NSHostingView(rootView: CompactToolbarPopover(title: "Rows", height: 400, done: {}) {
                    PopoverScrollView {
                        VStack(spacing: 0) {
                            ForEach(0..<40, id: \.self) { row in
                                Text(verbatim: "Row \(row)").frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                                Divider()
                            }
                        }
                    }
                }.environment(\.layoutDirection, direction))
                host.appearance = NSAppearance(named: appearance)
                let window = mountUnfocused(host)
                defer { window.close() }
                let label = "\(style == .legacy ? "legacy" : "overlay"), \(direction), \(appearance.rawValue)"
                let margin = CompactToolbarPopoverMetrics.margin
                let width = host.bounds.width
                let scrollView = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first)
                settle(host)
                XCTAssertEqual(scrollView.scrollerStyle, style, label)
                let scroller = try XCTUnwrap(scrollView.verticalScroller)
                XCTAssertFalse(scroller.isHidden, label)
                XCTAssertEqual(scroller.controlSize, .small, label)
                let frame = scroller.convert(scroller.bounds, to: host)
                XCTAssertEqual(frame.maxX, width, accuracy: 0.5, "Scroller on the physical right: \(label)")
                // An always-shown scroller fits inside the margin; an overlay
                // one is 15 points wide and floats with its knob in the margin.
                let allowance = style == .legacy ? 0 : NSScroller.scrollerWidth(for: .small, scrollerStyle: .overlay) - margin
                XCTAssertGreaterThanOrEqual(frame.minX, width - margin - allowance - 0.5, label)
                let lines = try horizontalLines(in: host).filter { $0.y > 60 && $0.y < 380 }
                XCTAssertGreaterThan(lines.count, 5, label)
                for line in lines {
                    XCTAssertEqual(line.minX, margin, accuracy: 1, "Row divider at y \(line.y): \(label)")
                    XCTAssertEqual(line.maxX, width - margin, accuracy: 1, "Row divider at y \(line.y): \(label)")
                }
            }
        }
    }

    /// An always-shown scroller appears when the rows outgrow the popover
    /// (a Filter section expands) and hides when they fit again; the rows
    /// keep the content edge throughout, never running into the margin.
    func testRowsKeepTheContentEdgeAsAnAlwaysShownScrollerComesAndGoes() throws {
        _ = NSApplication.shared
        let restore = overridePreferredScrollerStyle(.legacy)
        defer { restore() }
        final class Rows: ObservableObject { @Published var count = 3 }
        struct Content: View {
            @ObservedObject var rows: Rows
            var body: some View {
                CompactToolbarPopover(title: "Rows", height: 400, done: {}) {
                    PopoverScrollView {
                        VStack(spacing: 0) {
                            ForEach(0..<rows.count, id: \.self) { row in
                                Text(verbatim: "Row \(row)").frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                                Divider()
                            }
                        }
                    }
                }
            }
        }
        for (direction, appearance) in Self.directionsAndAppearances {
            let rows = Rows()
            let host = NSHostingView(rootView: Content(rows: rows).environment(\.layoutDirection, direction))
            host.appearance = NSAppearance(named: appearance)
            let window = mountUnfocused(host)
            defer { window.close() }
            let margin = CompactToolbarPopoverMetrics.margin
            let width = host.bounds.width
            let scrollView = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first)
            for (count, scrolls) in [(3, false), (40, true), (3, false)] {
                rows.count = count
                settle(host)
                settle(host)
                let label = "\(count) rows, \(direction), \(appearance.rawValue)"
                XCTAssertEqual(scrollView.verticalScroller.map { !$0.isHidden } ?? false, scrolls, label)
                let lines = try horizontalLines(in: host).filter { $0.y > 60 && $0.y < 380 }
                XCTAssertGreaterThanOrEqual(lines.count, count == 3 ? 3 : 6, label)
                for line in lines {
                    XCTAssertEqual(line.minX, margin, accuracy: 1, "Row divider at y \(line.y): \(label)")
                    XCTAssertEqual(line.maxX, width - margin, accuracy: 1, "Row divider at y \(line.y): \(label)")
                }
            }
        }
    }

    /// F6: Filter and Sort share one circled shape and show "active" the
    /// same way: the filled symbol in the accent.
    func testFilterAndSortToolbarIconsShareTheCircledShapeAndActiveFill() throws {
        _ = NSApplication.shared
        for symbol in [ToolbarStateIcon.filterSymbol, ToolbarStateIcon.sortSymbol] {
            XCTAssertTrue(symbol.hasSuffix(".circle"), symbol)
            for active in [false, true] {
                let name = ToolbarStateIcon.systemName(symbol, isActive: active)
                XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
                XCTAssertEqual(name.hasSuffix(".fill"), active, name)
                let host = NSHostingView(rootView: ToolbarStateIcon(symbol: symbol, isActive: active)
                    .font(.system(size: 40)).padding(4).environment(\.colorScheme, .light))
                host.appearance = NSAppearance(named: .aqua)
                let window = mountUnfocused(host)
                defer { window.close() }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                var accentPixels = 0
                for x in 0..<bitmap.pixelsWide {
                    for y in 0..<bitmap.pixelsHigh {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                              color.alphaComponent > 0.9 else { continue }
                        // Louppe purple: red and blue well above green; native ink is gray.
                        if color.redComponent - color.greenComponent > 0.12,
                           color.blueComponent - color.greenComponent > 0.18 { accentPixels += 1 }
                    }
                }
                if active {
                    XCTAssertGreaterThan(accentPixels, 200, "\(name) must fill in the accent")
                } else {
                    XCTAssertEqual(accentPixels, 0, "\(name) stays native when inactive")
                }
            }
        }
    }

    func testValueMenuKeepsItsTargetAndAccessibleValueInBothDirections() async throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let host = NSHostingView(rootView: ValueMenu("Order", value: "Newest", selection: .constant(true)) {
                Text("Newest").tag(true)
                Text("Oldest").tag(false).disabled(true)
            }
            .accessibilityIdentifier("louppe.testOrder")
            .frame(width: 180)
            .environment(\.layoutDirection, direction)
            .environment(\.accessibilityEnabled, true))
            let window = mount(host)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThanOrEqual(host.fittingSize.height, 22)
            let elements = accessibilityElements(in: host)
            let menu = try XCTUnwrap(elements.first { accessibilityString($0, "accessibilityIdentifier") == "louppe.testOrder" },
                "\(elements.map { [String(describing: type(of: $0)), accessibilityString($0, "accessibilityIdentifier") ?? "-", accessibilityString($0, "accessibilityLabel") ?? "-", accessibilityString($0, "accessibilityValue") ?? "-"] })")
            XCTAssertEqual(accessibilityString(menu, "accessibilityLabel"), "Order")
            XCTAssertEqual(accessibilityString(menu, "accessibilityValue"), "Newest")
            let frame = try XCTUnwrap(menu.value(forKey: "accessibilityFrame") as? NSValue).rectValue
            XCTAssertGreaterThanOrEqual(frame.height, 22, "The accessible target must include the label's full minimum height")
        }
    }

    func testSortMenusListTitledChoicesUnderThePopoverCheckboxStyle() throws {
        let suite = "ToolbarPopoverTests.Menus.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(reviewDefaults: defaults)
        // RootView's app-wide toggle style, as the real popover inherits it.
        let host = NSHostingView(rootView: SortView(store: store).toggleStyle(LouppeToggleStyle()))
        let window = mount(host)
        defer { window.close() }
        let buttons = descendants(host).compactMap { $0 as? NSPopUpButton }
        XCTAssertEqual(buttons.count, 2, "Sort by and Order")
        var titles: [[String]] = []
        for button in buttons {
            let menu = try XCTUnwrap(button.menu)
            // SwiftUI fills the menu just before it opens; ask its coordinator
            // directly so no menu appears on screen.
            let coordinator = try XCTUnwrap(menu.delegate as? NSObject)
            let willShow = NSSelectorFromString("popUpButtonCell:willShowMenu:")
            XCTAssertTrue(coordinator.responds(to: willShow), "SwiftUI changed how it fills menus; update this probe")
            coordinator.perform(willShow, with: button.cell, with: menu)
            let choices = menu.items.filter { !$0.isSeparatorItem }
            XCTAssertFalse(choices.isEmpty)
            for item in choices {
                XCTAssertFalse(item.title.isEmpty, "A choice lost its title")
                XCTAssertNil(item.image, "\(item.title) must not show a checkbox image")
            }
            titles.append(choices.map(\.title))
        }
        XCTAssertTrue(titles.contains { $0.contains(L10n.text("Date taken")) })
        XCTAssertTrue(titles.contains { $0.contains(store.sort.key.ascendingLabel) })
    }

    func testEscapeDismissesEachPopoverWithoutResettingItsState() throws {
        let suite = "ToolbarPopoverTests.Escape.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(reviewDefaults: defaults)
        store.filter.searchText = "keep this query"
        store.sort.key = .name
        let filter = store.filter
        let sort = store.sort
        for isFilter in [false, true] {
            store.isFilterPresented = isFilter
            store.isSortPresented = !isFilter
            let host = NSHostingView(rootView: isFilter
                ? AnyView(FilterView(store: store)) : AnyView(SortView(store: store)))
            let window = mount(host)
            defer { window.close() }
            let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            XCTAssertTrue(host.performKeyEquivalent(with: escape))
            settle(host)
            XCTAssertFalse(store.isFilterPresented)
            XCTAssertFalse(store.isSortPresented)
            XCTAssertEqual(store.filter, filter)
            XCTAssertEqual(store.sort, sort)
        }
    }

    func testPopoversHaveNoDoneButtonAndResetSitsBesideTheTitle() async throws {
        let suite = "ToolbarPopoverTests.Reset.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(reviewDefaults: defaults)
        for (isFilter, title) in [(true, L10n.text("Filter")), (false, L10n.text("Sort"))] {
            let host = NSHostingView(rootView: (isFilter
                ? AnyView(FilterView(store: store)) : AnyView(SortView(store: store)))
                .environment(\.accessibilityEnabled, true))
            let window = mount(host)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let elements = accessibilityElements(in: host)
            let labels = elements.compactMap { accessibilityString($0, "accessibilityLabel") }
            XCTAssertFalse(labels.contains(L10n.text("Done")), "\(title) applies choices at once; no Done button")
            let reset = try XCTUnwrap(elements.first { accessibilityString($0, "accessibilityLabel") == L10n.text("Reset") })
            let heading = try XCTUnwrap(elements.first { accessibilityString($0, "accessibilityLabel") == title })
            let resetFrame = try XCTUnwrap(reset.value(forKey: "accessibilityFrame") as? NSValue).rectValue
            let headingFrame = try XCTUnwrap(heading.value(forKey: "accessibilityFrame") as? NSValue).rectValue
            XCTAssertLessThan(abs(resetFrame.midY - headingFrame.midY), 6, "Reset shares the title's row")
            XCTAssertGreaterThan(resetFrame.minX, headingFrame.maxX)
        }
    }

    func testSortResetRestoresTheSettingsOrderAndGrouping() throws {
        let suite = "ToolbarPopoverTests.SortReset.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SessionStore(reviewDefaults: defaults)
        XCTAssertFalse(store.isSortActive)
        store.sort.key = .name
        store.sort.ascending = false
        store.isGroupingEnabled.toggle()
        XCTAssertTrue(store.isSortActive)
        store.resetSort()
        XCTAssertEqual(store.sort, ReviewPreferences.load(from: defaults).defaultSort)
        XCTAssertFalse(store.isSortActive)
    }

    func testToolbarPopoversShareTheirScaffoldAndOwnedDropdownsStayModern() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let views = repository.appendingPathComponent("Sources/Louppe/Views")
        for file in ["SortView.swift", "FilterView.swift"] {
            let source = try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(source.contains(".padding(14)"), "Popover margins belong to the scaffold")
            XCTAssertFalse(source.contains(".keyboardShortcut(.cancelAction)"), "Esc belongs to the scaffold")
        }
        let deprecated = try NSRegularExpression(pattern:
            #"\.pickerStyle\s*\(\s*\.menu\s*\)|\.menuStyle\s*\(\s*\.(?:borderedButton|borderlessButton)\s*\)"#)
        for file in ["SortView.swift", "MediaTrackSelectionControls.swift", "ReviewShortcutsSettingsView.swift", "WelcomeView.swift"] {
            let source = try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            XCTAssertEqual(deprecated.numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source)),
                           0, "\(file) must not reintroduce legacy dropdown styles")
        }
    }

    private func accessibilityString(_ object: NSObject, _ name: String) -> String? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? String
    }

    private func accessibilityElements(in root: NSView) -> [NSObject] {
        var result: [NSObject] = []
        var visited: Set<ObjectIdentifier> = []
        func walk(_ object: NSObject) {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return }
            result.append(object)
            let selector = NSSelectorFromString("accessibilityChildren")
            if object.responds(to: selector),
               let children = object.perform(selector)?.takeUnretainedValue() as? [NSObject] {
                children.forEach(walk)
            }
            if let view = object as? NSView {
                for child in NSAccessibility.unignoredChildren(from: [view]) {
                    if let child = child as? NSObject { walk(child) }
                }
                view.subviews.forEach(walk)
            }
        }
        for child in NSAccessibility.unignoredChildren(from: [root]) {
            if let child = child as? NSObject { walk(child) }
        }
        walk(root)
        return result
    }

    private func mount<V: View>(_ host: NSHostingView<V>) -> NSWindow {
        _ = NSApplication.shared
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        settle(host)
        return window
    }

    /// Answers `NSScroller.preferredScrollerStyle` with `style` until the
    /// returned closure runs; AppKit and SwiftUI both read it when laying out.
    private func overridePreferredScrollerStyle(_ style: NSScroller.Style) -> () -> Void {
        let method = class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle))!
        let block: @convention(block) (AnyObject) -> Int = { _ in style.rawValue }
        let original = method_setImplementation(method, imp_implementationWithBlock(block))
        NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        return {
            method_setImplementation(method, original)
            NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        }
    }

    /// Pixel checks run in both appearances: Light dividers are dark and
    /// translucent, Dark ones light, so neither depends on the Mac's setting.
    private static let directionsAndAppearances: [(LayoutDirection, NSAppearance.Name)] =
        [LayoutDirection.leftToRight, .rightToLeft].flatMap { direction in
            [NSAppearance.Name.aqua, .darkAqua].map { (direction, $0) }
        }

    /// Mounts offscreen without making the window key.
    private func mountUnfocused<V: View>(_ host: NSHostingView<V>) -> NSWindow {
        _ = NSApplication.shared
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        settle(host)
        return window
    }

    /// One-point rules drawn across most of the view, in points from the top.
    private func horizontalLines(in host: NSView) throws -> [(y: CGFloat, minX: CGFloat, maxX: CGFloat)] {
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        func pixel(_ x: Int, _ y: Int) -> [Int] {
            var value = [Int](repeating: 0, count: 4)
            bitmap.getPixel(&value, atX: x, y: y)
            return value
        }
        // The longest run that differs from the row's own margin colour. The
        // popover's material isn't drawn here, so the background is clear and
        // alpha counts: a Light divider is black at low alpha.
        var runs: [(Int, Int)?] = []
        for y in 0..<bitmap.pixelsHigh {
            let background = pixel(1, y)
            var best: (Int, Int)?
            var start: Int?
            for x in 0...bitmap.pixelsWide {
                let differs = x < bitmap.pixelsWide
                    && zip(pixel(x, y), background).map { abs($0 - $1) }.reduce(0, +) > 9
                if differs, start == nil { start = x }
                if !differs, let first = start {
                    if (x - first) > (best.map { $0.1 - $0.0 } ?? 0) { best = (first, x) }
                    start = nil
                }
            }
            runs.append(best.flatMap { CGFloat($0.1 - $0.0) > CGFloat(bitmap.pixelsWide) * 0.6 ? $0 : nil })
        }
        var lines: [(y: CGFloat, minX: CGFloat, maxX: CGFloat)] = []
        var y = 0
        while y < runs.count {
            guard let run = runs[y] else { y += 1; continue }
            var end = y
            while end + 1 < runs.count, runs[end + 1] != nil { end += 1 }
            if CGFloat(end - y + 1) <= scale {
                lines.append((CGFloat(y) / scale, CGFloat(run.0) / scale, CGFloat(run.1) / scale))
            }
            y = end + 1
        }
        return lines
    }

    private func settle(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
