// Helper for verify.sh. Reads window state, generates disposable photos and,
// only during a desktop handover, posts keys to one Louppe process.
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func fail(_ message: String, _ code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("louppe_probe: \(message)\n".utf8))
    exit(code)
}

/// One window-server row. Bounds use the top-left global origin, like Accessibility.
struct WindowRow: Equatable {
    var id: Int
    var onscreen: Bool
    var layer: Int
    var frame: CGRect
    var title: String
}

/// Every row owned by `pid`, all layers, desktop elements included.
func windowRows(pid: pid_t) -> [WindowRow] {
    guard let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else {
        fail("window list unavailable", 1)
    }
    return list.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid }.map { info in
        let bounds = info[kCGWindowBounds as String] as? [String: Double] ?? [:]
        return WindowRow(
            id: info[kCGWindowNumber as String] as? Int ?? 0,
            onscreen: (info[kCGWindowIsOnscreen as String] as? Bool) == true,
            layer: info[kCGWindowLayer as String] as? Int ?? 0,
            frame: CGRect(
                x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0,
                width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0),
            title: info[kCGWindowName as String] as? String ?? "")
    }
}

/// Prints `id onscreen layer x y w h title` for each window owned by `pid`.
func windows(pid: pid_t) {
    for row in windowRows(pid: pid) {
        let fields = [
            String(row.id), row.onscreen ? "1" : "0", String(row.layer),
            String(Int(row.frame.minX)), String(Int(row.frame.minY)),
            String(Int(row.frame.width)), String(Int(row.frame.height)), row.title,
        ]
        print(fields.joined(separator: "\t"))
    }
}

/// The app's main window frame from Accessibility (top-left origin), read without raising it.
func accessibilityMainWindowFrame(pid: pid_t) -> CGRect? {
    let app = AXUIElementCreateApplication(pid)
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &value) == .success,
          let window = value, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
    let element = window as! AXUIElement
    var position = CGPoint.zero, size = CGSize.zero
    var raw: AnyObject?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &raw) == .success,
          let positionValue = raw, AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &raw) == .success,
          let sizeValue = raw, AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: position, size: size)
}

enum MainWindowMatch: String, Equatable {
    /// The row's bounds equal the Accessibility main window's frame.
    case accessibility
    /// Accessibility had no main window (a locked screen, or the host isn't trusted), so the
    /// largest row at least as big as Louppe's smallest main window (Welcome) was taken.
    case size
}

enum MainWindowSelection: Equatable {
    /// The main window's window-server row: capturable by ID.
    case surface(id: Int, frame: CGRect, match: MainWindowMatch)
    /// Stage Manager shows the inactive window as a strip thumbnail; the server row is the
    /// thumbnail, and neither `screencapture -l` nor ScreenCaptureKit can capture the window.
    /// `window` is the Accessibility frame when Accessibility answered.
    case stageManagerStrip(id: Int, thumbnail: CGRect, window: CGRect?)
    /// Accessibility sees a main window that has no matching window-server surface.
    case noSurface(window: CGRect)
    /// Neither Accessibility nor the window list shows a main window.
    case noMainWindow
}

/// `MainWindowLayout.welcome.minimumContentSize` in WindowContentLayout.swift; every main-window
/// layout is at least this big, and a Stage Manager thumbnail is smaller.
let smallestMainWindow = CGSize(width: 456, height: 180)

/// Stage Manager scales an inactive window into a strip thumbnail of about 160-200 x 165-187
/// points (15 December traces) that drifts with the strip's parallax at a screen's left edge,
/// from x = -271 to 16 on the main display, while Accessibility keeps the real frame. The
/// origin must lie at most 300 points left or 40 points right of a display's left edge.
func looksLikeStripThumbnail(_ frame: CGRect, screenLeftEdges: [CGFloat]) -> Bool {
    (120...260).contains(frame.width) && (100...260).contains(frame.height)
        && screenLeftEdges.contains { (($0 - 300)...($0 + 40)).contains(frame.minX) }
}

/// Picks the main window's row by its Accessibility frame instead of guessing by width, so a
/// helper panel or a Stage Manager thumbnail can't pass as the session window. Whether the
/// window shows the opened folder is `verify.sh launch`'s readiness check, not this one.
func selectMainWindow(
    rows: [WindowRow], main: CGRect?, stageManager: Bool, screenLeftEdges: [CGFloat] = [0]
) -> MainWindowSelection {
    let sized = rows.filter { $0.layer == 0 && $0.frame.width > 0 && $0.frame.height > 0 }
    let normal = sized.filter(\.onscreen)
    let thumbnail = stageManager
        ? normal.first(where: { looksLikeStripThumbnail($0.frame, screenLeftEdges: screenLeftEdges) }) : nil
    guard let main, main.width > 0, main.height > 0 else {
        if let row = normal.filter({
            $0.frame.width >= smallestMainWindow.width && $0.frame.height >= smallestMainWindow.height
        }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
            return .surface(id: row.id, frame: row.frame, match: .size)
        }
        if let thumbnail { return .stageManagerStrip(id: thumbnail.id, thumbnail: thumbnail.frame, window: nil) }
        return .noMainWindow
    }
    let close = { (a: CGFloat, b: CGFloat) in abs(a - b) <= 2 }
    // An offscreen row with the exact frame still captures by ID (`screencapture -l`).
    if let row = sized.first(where: {
        close($0.frame.minX, main.minX) && close($0.frame.minY, main.minY)
            && close($0.frame.width, main.width) && close($0.frame.height, main.height)
    }) {
        return .surface(id: row.id, frame: row.frame, match: .accessibility)
    }
    if let thumbnail { return .stageManagerStrip(id: thumbnail.id, thumbnail: thumbnail.frame, window: main) }
    return .noSurface(window: main)
}

func stageManagerEnabled() -> Bool {
    (CFPreferencesCopyAppValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString)
        as? Bool) == true
}

func size(_ rect: CGRect) -> String { "\(Int(rect.width))x\(Int(rect.height))" }

/// Prints `id w h match` of the main window's capturable surface, or explains why there is none.
/// Exit 0 surface, 4 Stage Manager strip, 5 no surface, 6 no Accessibility main window.
func mainWindow(pid: pid_t) -> Never {
    switch selectMainWindow(
        rows: windowRows(pid: pid), main: accessibilityMainWindowFrame(pid: pid),
        stageManager: stageManagerEnabled(), screenLeftEdges: NSScreen.screens.map(\.frame.minX))
    {
    case let .surface(id, frame, match):
        print("\(id)\t\(Int(frame.width))\t\(Int(frame.height))\t\(match.rawValue)")
        exit(0)
    case let .stageManagerStrip(id, thumbnail, window):
        let full = window.map { " (window \(size($0)))" } ?? ""
        fail("Stage Manager shows window \(id) as a \(size(thumbnail)) strip thumbnail\(full); it can't be captured until Louppe is on stage", 4)
    case let .noSurface(window):
        fail("the \(size(window)) main window has no matching window-server surface", 5)
    case .noMainWindow:
        fail("no main window: Accessibility reports none and no window-server row is \(size(CGRect(origin: .zero, size: smallestMainWindow))) or larger", 6)
    }
}

/// Regression cases for `selectMainWindow`, from the 15 December 2026 relaunch traces.
func selfTest() {
    let session = CGRect(x: 0, y: 33, width: 1512, height: 949)
    func row(_ id: Int, _ x: Int, _ y: Int, _ w: Int, _ h: Int, layer: Int = 0, onscreen: Bool = true) -> WindowRow {
        WindowRow(id: id, onscreen: onscreen, layer: layer, frame: CGRect(x: x, y: y, width: w, height: h), title: "")
    }
    let full = CGRect(x: 0, y: 33, width: 1512, height: 949)
    let cases: [(String, [WindowRow], CGRect?, Bool, MainWindowSelection, [CGFloat])] = [
        ("session on stage", [row(5851, 0, 33, 1512, 949)], session, true,
         .surface(id: 5851, frame: full, match: .accessibility), [0]),
        ("strip thumbnail, fresh folder", [row(5951, -271, 518, 200, 165)], session, true,
         .stageManagerStrip(id: 5951, thumbnail: CGRect(x: -271, y: 518, width: 200, height: 165), window: session), [0]),
        ("strip thumbnail at the screen edge", [row(5868, 16, 146, 160, 187)], session, true,
         .stageManagerStrip(id: 5868, thumbnail: CGRect(x: 16, y: 146, width: 160, height: 187), window: session), [0]),
        ("not yet ordered in", [row(5855, 0, 0, 0, 0, onscreen: false)], session, true, .noSurface(window: session), [0]),
        ("wide helper row is not the main window", [row(7, 0, 0, 1512, 24, layer: 25), row(8, 300, 300, 600, 400)],
         session, false, .noSurface(window: session), [0]),
        ("small row without Stage Manager", [row(9, -271, 518, 200, 165)], session, false, .noSurface(window: session), [0]),
        ("Welcome window is selected by its own frame",
         [row(3, 528, 380, 456, 220)], CGRect(x: 528, y: 380, width: 456, height: 220), true,
         .surface(id: 3, frame: CGRect(x: 528, y: 380, width: 456, height: 220), match: .accessibility), [0]),
        ("locked screen: no Accessibility, session row by size",
         [row(7, 0, 0, 1512, 24, layer: 25), row(30, 10, 10, 300, 120), row(6149, 0, 33, 1512, 949)], nil, true,
         .surface(id: 6149, frame: full, match: .size), [0]),
        ("no Accessibility, strip thumbnail", [row(5951, -271, 518, 200, 165)], nil, true,
         .stageManagerStrip(id: 5951, thumbnail: CGRect(x: -271, y: 518, width: 200, height: 165), window: nil), [0]),
        ("no Accessibility, only a small row", [row(9, -271, 518, 200, 165)], nil, false, .noMainWindow, [0]),
        ("locked screen without the session row: a helper is no strip thumbnail",
         [row(7, 0, 0, 1512, 24, layer: 25), row(30, 10, 10, 300, 120)], nil, true, .noMainWindow, [0]),
        ("thumbnail-sized row mid-screen is no strip thumbnail", [row(31, 600, 400, 200, 165)], session, true,
         .noSurface(window: session), [0]),
        ("strip thumbnail at a second display's left edge", [row(32, 1500, 300, 190, 170)], session, true,
         .stageManagerStrip(id: 32, thumbnail: CGRect(x: 1500, y: 300, width: 190, height: 170), window: session),
         [0, 1512]),
        ("a row at a display's right edge is no strip thumbnail", [row(32, 1500, 300, 190, 170)], session, true,
         .noSurface(window: session), [-1512, 0]),
        ("a helper far left of the main display's edge is no strip thumbnail", [row(33, -450, 300, 200, 165)],
         session, true, .noSurface(window: session), [-1512, 0]),
        ("offscreen row with the exact frame is still the main window",
         [row(5851, 0, 33, 1512, 949, onscreen: false)], session, true,
         .surface(id: 5851, frame: full, match: .accessibility), [0]),
    ]
    var failures = 0
    for (name, rows, main, stage, expected, edges) in cases {
        let actual = selectMainWindow(rows: rows, main: main, stageManager: stage, screenLeftEdges: edges)
        if actual != expected {
            failures += 1
            print("FAIL \(name): \(actual) != \(expected)")
        }
    }
    print(failures == 0 ? "selftest: \(cases.count) passed" : "selftest: \(failures) of \(cases.count) failed")
    exit(failures == 0 ? 0 : 1)
}

/// Writes `count` labeled 3:2 and 2:3 JPEGs into `directory`.
func fixtures(directory: URL, count: Int) {
    let hues: [CGFloat] = [0.02, 0.10, 0.18, 0.33, 0.50, 0.58, 0.70, 0.80, 0.90, 0.95]
    for index in 0..<count {
        let portrait = index % 4 == 3
        let width = portrait ? 1000 : 1500
        let height = portrait ? 1500 : 1000
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { fail("could not create bitmap", 1) }
        let hue = hues[index % hues.count]
        let top = NSColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1).cgColor
        let bottom = NSColor(hue: hue, saturation: 0.75, brightness: 0.35, alpha: 1).cgColor
        let gradient = CGGradient(colorsSpace: nil, colors: [top, bottom] as CFArray, locations: [0, 1])!
        context.drawLinearGradient(
            gradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])
        // A sharp-edged subject so focus tools have something to mark.
        context.setFillColor(NSColor(white: 0.95, alpha: 1).cgColor)
        context.fill(CGRect(x: width / 3, y: height / 3, width: width / 3, height: height / 3))
        let label = String(format: "VERIFY %02d", index + 1) as NSString
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        label.draw(at: CGPoint(x: 60, y: 60), withAttributes: [
            .font: NSFont.boldSystemFont(ofSize: CGFloat(height) / 9),
            .foregroundColor: NSColor.white,
        ])
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { fail("could not render fixture", 1) }
        let url = directory.appendingPathComponent(String(format: "verify-%02d.jpg", index + 1))
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) else { fail("could not create \(url.path)", 1) }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { fail("could not write \(url.path)", 1) }
        print(url.path)
    }
}

let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
    "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
    "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
    "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    "return": 36, "space": 49, "escape": 53, "delete": 51,
    "left": 123, "right": 124, "down": 125, "up": 126,
]

/// Handover only: posts one key press to `pid` while that process is frontmost.
/// Louppe ignores session keys while it is inactive, so a background press would
/// prove nothing; refusing keeps the probe from implying otherwise.
func press(pid: pid_t, key: String, command: Bool) {
    guard ProcessInfo.processInfo.environment["LOUPPE_FOREGROUND_UI"] == "1" else {
        fail("press needs a desktop handover (LOUPPE_FOREGROUND_UI=1)")
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
        fail("pid \(pid) is not frontmost; Louppe routes session keys only while active")
    }
    guard let code = keyCodes[key.lowercased()] else { fail("unknown key \(key)") }
    let source = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else {
            fail("could not create key event", 1)
        }
        // New events carry a source marker (0x20000000) that a real key press
        // doesn't; Louppe would read it as a held modifier and ignore Return.
        event.flags = command ? .maskCommand : []
        event.postToPid(pid)
        usleep(60_000)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "windows" where arguments.count == 2:
    guard let pid = pid_t(arguments[1]) else { fail("bad pid") }
    windows(pid: pid)
case "main" where arguments.count == 2:
    guard let pid = pid_t(arguments[1]) else { fail("bad pid") }
    mainWindow(pid: pid)
case "selftest" where arguments.count == 1:
    selfTest()
case "fixtures" where arguments.count == 3:
    guard let count = Int(arguments[2]), (1...40).contains(count) else { fail("count must be 1-40") }
    fixtures(directory: URL(fileURLWithPath: arguments[1], isDirectory: true), count: count)
case "press" where arguments.count == 3 || arguments.count == 4:
    guard let pid = pid_t(arguments[1]) else { fail("bad pid") }
    press(pid: pid, key: arguments[2], command: arguments.count == 4 && arguments[3] == "--command")
default:
    fail("usage: louppe_probe windows <pid> | main <pid> | selftest | fixtures <dir> <count> | press <pid> <key> [--command]")
}
