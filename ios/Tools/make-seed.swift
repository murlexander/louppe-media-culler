// Makes the test library: one Bansko trip of 512 camera photos, home photos over a year,
// a short second trip, and the clutter every phone has. Usage: make-seed <pictures> <output>
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

struct Rand: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

struct Place { let lat, lon, altitude: Double }
let bansko = Place(lat: 41.8383, lon: 23.4885, altitude: 925)
let piste = Place(lat: 41.7905, lon: 23.4440, altitude: 1990)
let sofia = Place(lat: 42.6977, lon: 23.3219, altitude: 550)
let copenhagen = Place(lat: 55.6761, lon: 12.5683, altitude: 5)
let malmo = Place(lat: 55.6050, lon: 13.0038, altitude: 12)
let lisbon = Place(lat: 38.7223, lon: -9.1393, altitude: 60)

/// `bare` is a film scan, an export or a photo from a message: nothing inside says where it came from.
enum Maker { case phone, camera, none, bare }

struct Shot {
    let name: String
    let scene: String      // ground truth for stacking
    let kind: String       // camera, receipt, saved, screenshot; `bare` files count as camera
    let date: Date
    let place: Place?
    let maker: Maker
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else { fatalError("usage: make-seed <pictures> <output>") }
let output = URL(fileURLWithPath: arguments[2])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let context = CIContext(options: [.cacheIntermediates: false])
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

// The two framed diptychs are left out: nobody takes those on a phone.
let pictures = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: arguments[1]), includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "jpg" && !["55583642494", "55583869805"].contains($0.deletingPathExtension().lastPathComponent) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
    .map { CIImage(contentsOf: $0)! }

func date(_ text: String) -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "Europe/Sofia")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.date(from: text)!
}

func metadata(_ shot: Shot) -> [CFString: Any] {
    if shot.maker == .bare { return [kCGImageDestinationLossyCompressionQuality: 0.72] }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "Europe/Sofia")
    formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
    let stamp = formatter.string(from: shot.date)
    let offset = formatter.timeZone.secondsFromGMT(for: shot.date) / 3600
    var exif: [CFString: Any] = [
        kCGImagePropertyExifDateTimeOriginal: stamp, kCGImagePropertyExifDateTimeDigitized: stamp,
        kCGImagePropertyExifOffsetTimeOriginal: String(format: "+%02d:00", offset),
        kCGImagePropertyExifSubsecTimeOriginal: String(format: "%03d", Int(shot.date.timeIntervalSince1970 * 1000) % 1000)]
    var tiff: [CFString: Any] = [kCGImagePropertyTIFFDateTime: stamp]
    switch shot.maker {
    case .phone: tiff[kCGImagePropertyTIFFMake] = "Apple"; tiff[kCGImagePropertyTIFFModel] = "iPhone 17 Pro"
    case .camera: tiff[kCGImagePropertyTIFFMake] = "FUJIFILM"; tiff[kCGImagePropertyTIFFModel] = "X-T5"
    case .none, .bare: break
    }
    if shot.kind == "screenshot" { exif[kCGImagePropertyExifUserComment] = "Screenshot" }
    var result: [CFString: Any] = [kCGImagePropertyExifDictionary: exif, kCGImagePropertyTIFFDictionary: tiff,
                                   kCGImageDestinationLossyCompressionQuality: 0.72]
    if let place = shot.place {
        result[kCGImagePropertyGPSDictionary] = [
            kCGImagePropertyGPSLatitude: abs(place.lat), kCGImagePropertyGPSLatitudeRef: place.lat < 0 ? "S" : "N",
            kCGImagePropertyGPSLongitude: abs(place.lon), kCGImagePropertyGPSLongitudeRef: place.lon < 0 ? "W" : "E",
            kCGImagePropertyGPSAltitude: place.altitude, kCGImagePropertyGPSAltitudeRef: 0] as [CFString: Any]
    }
    return result
}

func write(_ image: CGImage, _ shot: Shot, png: Bool = false) {
    let url = output.appendingPathComponent(shot.name + (png ? ".png" : ".jpg"))
    let type = png ? UTType.png : UTType.jpeg
    let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, metadata(shot) as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { fatalError("write \(url.path)") }
    // simctl addmedia dates a picture by its file, not by its EXIF.
    try! FileManager.default.setAttributes([.modificationDate: shot.date], ofItemAtPath: url.path)
}

/// How a scene frames its picture, and how far each further shot strays from that.
struct Framing { let picture: Int; let crop: CGRect; let portrait: Bool; let mirrored: Bool }

func render(_ framing: Framing, wobble: Double, seed: UInt64) -> CGImage {
    var random = Rand(state: seed)
    func jitter(_ amount: Double) -> Double { Double.random(in: -amount...amount, using: &random) }
    var image = pictures[framing.picture]
    let extent = image.extent
    if framing.mirrored {
        image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -extent.width, y: 0))
    }
    // Leave a margin inside the crop, so that moving the frame never shows an edge.
    let zoom = 1.10 + wobble * 0.10 + (wobble > 0 ? Double.random(in: 0...(wobble * 0.16), using: &random) : 0)
    let size = framing.portrait ? CGSize(width: 3024, height: 4032) : CGSize(width: 4032, height: 3024)
    let area = CGRect(x: framing.crop.minX * extent.width, y: framing.crop.minY * extent.height,
                      width: framing.crop.width * extent.width, height: framing.crop.height * extent.height)
    let scale = max(size.width / area.width, size.height / area.height) * zoom
    let slack = CGSize(width: area.width * scale - size.width, height: area.height * scale - size.height)
    let dx = jitter(min(0.45, wobble * 0.40)) * Double(slack.width), dy = jitter(min(0.45, wobble * 0.40)) * Double(slack.height)
    image = image.transformed(by: CGAffineTransform(translationX: -area.midX, y: -area.midY)
        .concatenating(CGAffineTransform(rotationAngle: jitter(wobble * 0.018)))
        .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        .concatenating(CGAffineTransform(translationX: size.width / 2 + dx, y: size.height / 2 + dy)))
    image = image.samplingLinear()
    let exposure = CIFilter.exposureAdjust()
    exposure.inputImage = image; exposure.ev = Float(jitter(wobble * 0.30))
    image = exposure.outputImage!
    // Some frames of a burst are soft: that is what comparing is for.
    if wobble > 0, Double.random(in: 0...1, using: &random) < 0.28 {
        let blur = CIFilter.motionBlur()
        blur.inputImage = image.clampedToExtent(); blur.radius = Float.random(in: 14...46, using: &random)
        blur.angle = Float.random(in: 0...3, using: &random)
        image = blur.outputImage!
    }
    // Grain: without it the enlarged pictures compress to nothing and the speed figures would flatter.
    let noise = CIFilter.randomGenerator().outputImage!
        .transformed(by: CGAffineTransform(translationX: CGFloat(jitter(900)) - 2000, y: CGFloat(jitter(900)) - 2000))
        .applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.05, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0.05, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0.05, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: -0.025, y: -0.025, z: -0.025, w: 0)])
    image = noise.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: image])
    return context.createCGImage(image, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: sRGB)!
}

func draw(_ size: CGSize, _ body: (CGContext) -> Void) -> CGImage {
    let cg = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                       space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
    body(cg)
    NSGraphicsContext.restoreGraphicsState()
    return cg.makeImage()!
}

func text(_ string: String, _ x: Double, _ y: Double, _ size: Double, _ color: NSColor = .black, mono: Bool = false, bold: Bool = false) {
    let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color]).draw(at: CGPoint(x: x, y: y))
}

func screenshot(_ index: Int) -> CGImage {
    let size = CGSize(width: 1206, height: 2622)
    return draw(size) { cg in
        let dark = index % 3 == 0
        (dark ? NSColor(white: 0.08, alpha: 1) : .white).setFill(); cg.fill(CGRect(origin: .zero, size: size))
        let ink: NSColor = dark ? .white : .black
        text("9:4\(index % 10)", 120, 2510, 50, ink, bold: true)
        text(["Lift map", "Weather", "Messages", "Bus times", "Bookings"][index % 5], 60, 2290, 96, ink, bold: true)
        for row in 0..<9 {
            let y = 2060.0 - Double(row) * 210
            NSColor(hue: Double((row * 7 + index * 3) % 20) / 20, saturation: 0.45, brightness: 0.8, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: 60, y: y, width: 120, height: 120))
            text(["Todorka", "Banderitsa", "Shiligarnika", "Plato", "Gondola"][(row + index) % 5] + " \(row + 1)", 220, y + 62, 46, ink, bold: true)
            text("Open until 16:\(10 + row * 5)", 220, y + 8, 38, .gray)
        }
    }
}

func poster(_ index: Int) -> CGImage {
    draw(CGSize(width: 900, height: 900)) { cg in
        NSColor(hue: Double(index) / 8, saturation: 0.5, brightness: 0.9, alpha: 1).setFill(); cg.fill(CGRect(x: 0, y: 0, width: 900, height: 900))
        text(["Snow report", "Lift closed", "Saturday, 20:00", "Good morning"][index % 4], 90, 420, 88, .white, bold: true)
    }
}

func receipt(_ index: Int) -> CGImage {
    let paper = draw(CGSize(width: 1100, height: 2200)) { cg in
        NSColor(white: 0.97, alpha: 1).setFill(); cg.fill(CGRect(x: 0, y: 0, width: 1100, height: 2200))
        text(["MEHANA BANSKO", "SKI PASS OFFICE", "PHARMACY 24"][index % 3], 190, 2020, 78, mono: true)
        text("ul. Pirin \(12 + index), 2770", 250, 1950, 44, mono: true)
        var total = 0.0
        for row in 0..<14 {
            let price = Double((row * 37 + index * 53) % 240) / 10 + 2.4
            total += price
            let item = ["Shopska salad", "Kavarma", "Bread", "Water 0.5", "Ayran", "Coffee", "Baklava"][(row + index) % 7]
            text(item, 80, 1800 - Double(row) * 84, 50, mono: true)
            text(String(format: "%6.2f", price), 820, 1800 - Double(row) * 84, 50, mono: true)
        }
        text("- - - - - - - - - - - - - - -", 80, 600, 50, mono: true)
        text("TOTAL EUR", 80, 500, 68, mono: true); text(String(format: "%6.2f", total), 760, 500, 68, mono: true)
        text("CARD ****", 80, 400, 50, mono: true); text("THANK YOU", 390, 220, 60, mono: true)
    }
    return draw(CGSize(width: 3024, height: 4032)) { cg in
        NSColor(calibratedRed: 0.36, green: 0.25, blue: 0.17, alpha: 1).setFill(); cg.fill(CGRect(x: 0, y: 0, width: 3024, height: 4032))
        for line in 0..<60 {
            NSColor(white: 0, alpha: 0.05 + Double((line * 13) % 7) / 90).setFill()
            cg.fill(CGRect(x: 0, y: Double(line) * 68, width: 3024, height: 10 + Double((line * 31) % 30)))
        }
        cg.translateBy(x: 1512, y: 2016); cg.rotate(by: Double(index % 5 - 2) * 0.05); cg.scaleBy(x: 1.65, y: 1.65)
        cg.setShadow(offset: CGSize(width: 14, height: -18), blur: 40, color: NSColor(white: 0, alpha: 0.6).cgColor)
        cg.draw(paper, in: CGRect(x: -550, y: -1100, width: 1100, height: 2200))
    }
}

// MARK: The library

var jobs: [(Shot, () -> (CGImage, Bool))] = []
var random = Rand(state: 20261223)

/// 28 pictures, framed up to four ways, give over a hundred scenes that do look different.
var framings: [Framing] = []
for crop in [CGRect(x: 0, y: 0, width: 1, height: 1), CGRect(x: 0, y: 0.08, width: 0.52, height: 0.9),
             CGRect(x: 0.48, y: 0.02, width: 0.52, height: 0.9), CGRect(x: 0.22, y: 0.25, width: 0.5, height: 0.5)] {
    for picture in pictures.indices {
        framings.append(Framing(picture: picture, crop: crop, portrait: crop.width == 0.52, mirrored: crop.width == 0.5))
    }
}

var serial = 1000
func add(scene: String, framing: Framing, count: Int, start: Date, step: ClosedRange<Double>, wobble: Double, place: Place?, maker: Maker) -> Date {
    var clock = start
    for index in 0..<count {
        serial += 1
        let seed = UInt64(serial) &* 7919
        let spot = place.map { Place(lat: $0.lat + Double.random(in: -0.002...0.002, using: &random),
                                     lon: $0.lon + Double.random(in: -0.002...0.002, using: &random), altitude: $0.altitude) }
        jobs.append((Shot(name: "IMG_\(serial)", scene: scene, kind: "camera", date: clock, place: spot, maker: maker),
                     { (render(framing, wobble: index == 0 ? 0 : wobble, seed: seed), false) }))
        clock += Double.random(in: step, using: &random)
    }
    return clock
}

// Bansko, 14 to 20 February: 512 camera photos. Group sizes follow how people shoot:
// many singles, a lot of threes and fours, bursts of 8 to 12, three long series of about 20.
let sizes = [1, 3, 1, 5, 2, 1, 12, 1, 4, 1, 2, 22, 1, 3, 6, 1, 8, 1, 4, 2, 1, 9, 3, 1, 5, 1, 2, 14, 1, 6]
var remaining = 512, framingIndex = 0, sizeIndex = 0
let days = ["2026-02-14 10:40", "2026-02-15 08:35", "2026-02-16 09:05", "2026-02-17 08:50", "2026-02-18 09:20", "2026-02-19 08:40", "2026-02-20 09:30"].map(date)
let quota = [58, 96, 84, 90, 72, 76, 36]
for (day, start) in days.enumerated() {
    var clock = start, left = min(quota[day], remaining)
    while left > 0 {
        let count = min(left, sizes[sizeIndex % sizes.count]); sizeIndex += 1
        let framing = framings[framingIndex % framings.count]; framingIndex += 1
        let burst = count >= 8 && count < 20
        // One photo in nine has no place: tunnels, planes, cameras without GPS.
        let place: Place? = framingIndex % 9 == 0 ? nil : (day == 0 && framingIndex < 5 ? sofia : (framingIndex % 3 == 0 ? bansko : piste))
        clock = add(scene: "bansko-\(framingIndex)", framing: framing, count: count, start: clock,
                    step: burst ? 0.12...0.4 : (count >= 20 ? 3...14 : 1.5...9), wobble: burst ? 0.5 : 1, place: place,
                    maker: framingIndex % 25 == 7 ? .bare : framingIndex % 4 == 0 ? .camera : .phone)
        clock += Double.random(in: 150...900, using: &random)
        left -= count; remaining -= count
    }
}
precondition(remaining == 0)

// Clutter inside the trip.
for index in 0..<14 {
    let when = days[index % 7] + Double(index) * 1500 + 700
    jobs.append((Shot(name: "IMG_\(3000 + index)", scene: "screenshot-\(index)", kind: "screenshot", date: when, place: nil, maker: .none), { (screenshot(index), true) }))
}
for index in 0..<7 {
    let when = days[index] + 4 * 3600 + 900
    jobs.append((Shot(name: "IMG_\(3100 + index)", scene: "receipt-\(index)", kind: "receipt", date: when, place: bansko, maker: .phone), { (receipt(index), false) }))
}
// Small pictures saved from the web.
for index in 0..<8 {
    let when = days[index % 7] + 6 * 3600 + Double(index) * 60
    jobs.append((Shot(name: "received-\(index)", scene: "saved-\(index)", kind: "saved", date: when, place: nil, maker: .bare), { (poster(index), true) }))
}

// Home, a few photos a week over a year, with a day in Malmö that is too near to be a trip.
for week in 0..<44 {
    let start = date("2025-09-06 12:10") + Double(week) * 7 * 86400 + Double(week % 5) * 86400
    if start > days[0] - 86400 && start < days[6] + 86400 { continue }
    if start > date("2026-06-04 00:00") && start < date("2026-06-10 00:00") { continue }
    framingIndex += 1
    _ = add(scene: "home-\(week)", framing: framings[(framingIndex * 5) % framings.count], count: 1 + week % 2, start: start, step: 2...6, wobble: 1,
            place: week == 20 ? malmo : copenhagen, maker: .phone)
}
// Lisbon, four days in June.
for index in 0..<22 {
    framingIndex += 1
    _ = add(scene: "lisbon-\(index)", framing: framings[(framingIndex * 3) % framings.count], count: [1, 2, 1, 4][index % 4],
            start: date("2026-06-05 10:00") + Double(index / 6) * 86400 + Double(index % 6) * 2400, step: 2...6, wobble: 1, place: lisbon, maker: .phone)
}

let started = Date()
nonisolated(unsafe) let work = jobs
DispatchQueue.concurrentPerform(iterations: work.count) { index in
    autoreleasepool {
        let (shot, make) = work[index]
        let (image, png) = make()
        write(image, shot, png: png)
    }
}
let manifest = work.map { ["name": $0.0.name, "scene": $0.0.scene, "kind": $0.0.kind] }
try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("manifest.json"))
print("\(work.count) pictures in \(Int(Date().timeIntervalSince(started))) s")
