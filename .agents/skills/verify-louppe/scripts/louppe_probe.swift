// Helper for verify.sh. Reads window state, generates disposable photos and,
// only during a desktop handover, posts keys to one Louppe process.
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func fail(_ message: String, _ code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("louppe_probe: \(message)\n".utf8))
    exit(code)
}

/// Prints `id onscreen layer x y w h title` for each window owned by `pid`.
func windows(pid: pid_t) {
    let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
        fail("window list unavailable", 1)
    }
    for info in list where (info[kCGWindowOwnerPID as String] as? pid_t) == pid {
        let id = info[kCGWindowNumber as String] as? Int ?? 0
        let layer = info[kCGWindowLayer as String] as? Int ?? 0
        let onscreen = (info[kCGWindowIsOnscreen as String] as? Bool) == true ? 1 : 0
        let bounds = info[kCGWindowBounds as String] as? [String: Double] ?? [:]
        let title = info[kCGWindowName as String] as? String ?? ""
        let fields = [
            String(id), String(onscreen), String(layer),
            String(Int(bounds["X"] ?? 0)), String(Int(bounds["Y"] ?? 0)),
            String(Int(bounds["Width"] ?? 0)), String(Int(bounds["Height"] ?? 0)), title,
        ]
        print(fields.joined(separator: "\t"))
    }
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
        if command { event.flags = .maskCommand }
        event.postToPid(pid)
        usleep(60_000)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "windows" where arguments.count == 2:
    guard let pid = pid_t(arguments[1]) else { fail("bad pid") }
    windows(pid: pid)
case "fixtures" where arguments.count == 3:
    guard let count = Int(arguments[2]), (1...40).contains(count) else { fail("count must be 1-40") }
    fixtures(directory: URL(fileURLWithPath: arguments[1], isDirectory: true), count: count)
case "press" where arguments.count == 3 || arguments.count == 4:
    guard let pid = pid_t(arguments[1]) else { fail("bad pid") }
    press(pid: pid, key: arguments[2], command: arguments.count == 4 && arguments[3] == "--command")
default:
    fail("usage: louppe_probe windows <pid> | fixtures <dir> <count> | press <pid> <key> [--command]")
}
