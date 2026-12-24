import AppKit
import MapKit
import SwiftUI
import XCTest
@testable import Louppe

/// Layout captures of the map view. A hidden window cannot draw MapKit's Metal
/// layer, so Apple's own snapshot of the same region stands in for the tiles
/// and the area outline. Pins, zoom buttons, the legal link and Louppe's
/// controls are the live views.
@MainActor
enum MapCapture {
    /// A made-up trip: drawn pictures at invented points around New Zealand's South Island.
    static func trip(in folder: URL) throws -> [PhotoItem] {
        let stops: [(latitude: Double, longitude: Double, spread: Double, count: Int)] = [
            (-43.53, 172.64, 0.03, 18), (-43.75, 172.95, 0.06, 9), (-42.40, 173.68, 0.03, 14), (-41.29, 174.00, 0.08, 7),
            (-40.93, 172.97, 0.07, 22), (-41.76, 171.60, 0.02, 5), (-42.45, 171.20, 0.05, 8), (-43.39, 170.18, 0.04, 16),
            (-43.60, 170.14, 0.05, 11), (-44.00, 170.48, 0.05, 6), (-44.70, 169.14, 0.05, 13), (-45.03, 168.66, 0.05, 21),
            (-44.67, 167.93, 0.02, 12), (-45.87, 170.50, 0.04, 9), (-46.56, 169.60, 0.05, 1),
        ]
        var seed: UInt64 = 11
        func random() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 33) / Double(1 << 31)
        }
        var items: [PhotoItem] = []
        func add(_ place: PhotoGPSCoordinate?, stop: Int) throws {
            let index = items.count
            let name = String(format: "TRIP_%04d.jpg", index + 1)
            let url = folder.appendingPathComponent(name)
            let data = try picture(stop: stop, random: random)
            try data.write(to: url)
            items.append(PhotoItem(primaryFile: PhotoFile(id: name, url: url,
                captureDate: Date(timeIntervalSince1970: 1_790_000_000 + Double(stop) * 86_400 + Double(index) * 240),
                cameraModel: "Synthetic camera", lensModel: "23 mm fixture lens", fileSize: Int64(data.count), location: place)))
        }
        for (stop, place) in stops.enumerated() {
            for index in 0..<place.count {
                try add(PhotoGPSCoordinate(latitude: place.latitude + (random() - 0.5) * place.spread,
                                           longitude: place.longitude + (random() - 0.5) * place.spread), stop: stop)
                if index == 3, stop % 3 == 0 { for _ in 0..<4 { try add(nil, stop: stop) } }
            }
        }
        return items
    }

    /// Sky, sun, hills and water in a palette per stop.
    private static func picture(stop: Int, random: () -> Double) throws -> Data {
        let size = CGSize(width: 480, height: 320)
        let context = try XCTUnwrap(CGContext(data: nil, width: 480, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func color(_ hue: Double, _ saturation: Double, _ brightness: Double) -> CGColor {
            NSColor(colorSpace: .sRGB, hue: hue.truncatingRemainder(dividingBy: 1), saturation: saturation, brightness: brightness, alpha: 1).cgColor
        }
        let evening = stop % 4 == 2
        let top = color(evening ? 0.72 : 0.57, evening ? 0.35 : 0.45, evening ? 0.55 : 0.85)
        let low = color(evening ? 0.06 : 0.55, evening ? 0.45 : 0.12, 0.97)
        let sky = try XCTUnwrap(CGGradient(colorsSpace: nil, colors: [low, top] as CFArray, locations: [0, 1]))
        context.drawLinearGradient(sky, start: CGPoint(x: 0, y: 110), end: CGPoint(x: 0, y: size.height), options: [])
        for layer in 0..<3 {
            let base = 210 - Double(layer) * 45
            let hue = [0.60, 0.42, 0.28][layer] + Double(stop % 5) * 0.012
            context.setFillColor(color(hue, 0.18 + 0.14 * Double(layer), 0.66 - 0.16 * Double(layer)))
            context.move(to: .zero)
            context.addLine(to: CGPoint(x: 0, y: base))
            var x = 0.0
            while x < 480 {
                let next = x + 40 + random() * 70
                context.addQuadCurve(to: CGPoint(x: next, y: base + (random() - 0.5) * 70),
                                     control: CGPoint(x: (x + next) / 2, y: base + random() * 60))
                x = next
            }
            context.addLine(to: CGPoint(x: 560, y: 0))
            context.fillPath()
        }
        if stop % 2 == 0 {
            context.setFillColor(color(0.54, 0.5, evening ? 0.45 : 0.62))
            context.fill(CGRect(x: 0, y: 0, width: 480, height: 70 + random() * 30))
        }
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        return try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8]))
    }

    /// The day in the made-up trip names the stop.
    static func markSomeStops(_ store: SessionStore) {
        var seen: [Int: Int] = [:]
        var stops: [Int: [Int]] = [:]
        for (index, item) in store.items.enumerated() where item.location != nil {
            let stop = Int(((item.captureDate?.timeIntervalSince1970 ?? 0) - 1_790_000_000) / 86_400)
            let place = seen[stop, default: 0]
            seen[stop] = place + 1
            stops[stop, default: []].append(index)
            let rating: Rating
            switch stop % 5 {
            case 0: rating = .yes
            case 1: rating = place % 4 == 0 ? .yes : place % 4 == 1 ? .no : .undecided
            case 2: rating = place < 9 ? place % 3 == 0 ? .yes : .no : .undecided
            case 3: rating = .undecided
            default: rating = stop == 4 ? .no : place % 2 == 0 ? .yes : .no
            }
            item.setRating(rating, ratedAt: Date())
        }
        store.rebuildDerivedDataForTesting(sourceFolder: store.sourceFolder)
        store.setSelection(Set((stops[2] ?? []) + (stops[11] ?? [])))
        store.commitSelectionAnchor()
    }

    /// Runs after the view has settled, before the capture itself.
    static func compose(_ store: SessionStore, scenario: String) async throws {
        await wait("the located items") { store.mapReview.points != nil }
        guard store.mapReview.allowsAppleMaps, store.mapReview.points?.points.isEmpty == false else { return }
        await wait("the map") { store.mapReview.canvas?.pinsForTesting.isEmpty == false }
        let canvas = try XCTUnwrap(store.mapReview.canvas)
        if scenario.contains("-photo") {
            // One stop, as after two double-clicks.
            let town = store.items.indices.filter { (store.items[$0].location?.latitude ?? 0) < -44.98 && (store.items[$0].location?.longitude ?? 180) < 169 }
            canvas.fit(WorldRect.fitting(town.map { WorldPoint(store.items[$0].location!) }), animated: false)
        }
        if scenario.contains("-filter") {
            let area = GeoArea(south: -41.12, north: -40.76, west: 172.72, east: 173.2)
            let world = area.worldRect
            canvas.fit(world.insetBy(dx: -world.width * 0.35, dy: -world.height * 0.35), animated: false)
            store.showOnly(area)
            store.selectAllVisible()
            let version = store.mapReview.pointsVersion
            await wait("the filtered items") { store.mapReview.pointsVersion != version }
        }
        await wait("the pins of this zoom") {
            MapClusterLevel.step(pointsPerWorld: Double(canvas.mapView.bounds.width) / canvas.visibleRect.width) == canvas.levelForTesting?.step
        }
        // MapKit makes views only for the pins it shows.
        func shown() -> [PhotoPinView] { canvas.pinsForTesting.compactMap(canvas.pinViewForTesting).filter { $0.window != nil } }
        await wait("the pin views") { !shown().isEmpty }
        try await Task.sleep(for: .seconds(0.5))
        await wait("the thumbnails") { shown().allSatisfy(\.hasImage) }
        print("CAPTURE MAP \(scenario): \(canvas.pinsForTesting.count) pins, \(shown().count) shown, \(shown().filter(\.hasImage).count) with a picture")

        let size = canvas.view.bounds.size
        var base: NSImage?
        if !store.mapReview.isOffline {
            let options = MKMapSnapshotter.Options()
            options.mapRect = canvas.mapView.visibleMapRect
            options.size = size
            options.preferredConfiguration = canvas.mapView.preferredConfiguration
            options.appearance = canvas.view.effectiveAppearance
            let box = Box()
            MKMapSnapshotter(options: options).start(with: .global()) { result, _ in box.finish(result?.image) }
            await wait("Apple's snapshot", seconds: 20) { box.isFinished }
            base = try XCTUnwrap(box.image, "Apple's map did not load")
        }
        guard let container = shown().first?.superview else { return }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        canvas.view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let rect = CGRect(origin: .zero, size: size)
            if let base {
                base.draw(in: rect)
                // The live sheet lies under the names; here it covers them too.
                if canvas.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua {
                    NSColor.white.withAlphaComponent(MapCanvas.paperOpacity).setFill()
                    rect.fill(using: .sourceOver)
                }
            } else {
                // MapKit's own empty ground.
                (canvas.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.17, green: 0.175, blue: 0.18, alpha: 1)
                    : NSColor(srgbRed: 0.97, green: 0.96, blue: 0.94, alpha: 1)).setFill()
                rect.fill()
            }
            if case .area(let area) = store.filter.place {
                let bounds = MKMapRect(area.worldRect)
                let corners = [MKMapPoint(x: bounds.minX, y: bounds.minY), MKMapPoint(x: bounds.maxX, y: bounds.maxY)]
                    .map { canvas.mapView.convert($0.coordinate, toPointTo: canvas.view) }
                let path = NSBezierPath(rect: CGRect(x: corners[0].x, y: min(corners[0].y, corners[1].y),
                                                     width: corners[1].x - corners[0].x, height: abs(corners[1].y - corners[0].y)))
                NSColor.louppeAccentColor.withAlphaComponent(0.08).setFill()
                path.fill()
                NSColor.louppeAccentColor.setStroke()
                path.lineWidth = 2
                path.stroke()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        let still = NSImageView(frame: container.superview?.bounds ?? .zero)
        still.image = image
        still.imageScaling = .scaleAxesIndependently
        container.superview?.addSubview(still, positioned: .below, relativeTo: container)
        _ = await store.waitForPersistenceIdleForTesting()
        try await Task.sleep(for: .seconds(1))
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var result: NSImage??
        var isFinished: Bool { lock.withLock { result != nil } }
        var image: NSImage? { lock.withLock { result ?? nil } }
        func finish(_ image: NSImage?) { lock.withLock { result = .some(image) } }
    }

    private static func wait(_ what: String, seconds: Double = 8, until predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for \(what)")
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
