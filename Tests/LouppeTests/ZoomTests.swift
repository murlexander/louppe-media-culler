import AppKit
import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Louppe

@MainActor
final class ZoomTests: XCTestCase {
    func testActualScrollViewReloadsSameIDPhysicalReplacement() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "louppe-zoom-replacement-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("SAME.JPG")
        let fixedDate = Date(timeIntervalSince1970: 1_650_000_000)
        try writeJPEG(width: 1600, height: 1200, to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedDate],
            ofItemAtPath: url.path
        )
        let first = makeItem(
            "SAME.JPG",
            url: url,
            modificationDate: fixedDate
        )

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        let scrollView = ActualSizeScrollView(
            frame: window.contentView!.bounds
        )
        window.contentView = scrollView
        let viewport = ActualSizeViewport()
        scrollView.configure(
            item: first,
            preview: nil,
            showsClippingWarnings: false,
            viewport: viewport,
            onLoading: { _ in }
        )
        let firstDocument = try await waitForScrollableDocument(
            in: scrollView
        )

        try writeJPEG(width: 1200, height: 1800, to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: fixedDate],
            ofItemAtPath: url.path
        )
        let replacement = makeItem(
            "SAME.JPG",
            url: url,
            modificationDate: fixedDate
        )
        XCTAssertNotEqual(first.contentRevision, replacement.contentRevision)

        scrollView.configure(
            item: replacement,
            preview: nil,
            showsClippingWarnings: false,
            viewport: viewport,
            onLoading: { _ in }
        )
        let replacementDocument = try await waitForScrollableDocument(
            in: scrollView,
            differentFrom: firstDocument
        )

        XCTAssertNotEqual(firstDocument, replacementDocument)
        scrollView.prepareForRemoval()
    }

    private func makeItem(_ id: String) -> PhotoItem {
        makeItem(id, url: URL(fileURLWithPath: "/tmp/\(id)"))
    }

    private func makeItem(_ id: String, url: URL) -> PhotoItem {
        makeItem(id, url: url, modificationDate: nil)
    }

    private func makeItem(
        _ id: String,
        url: URL,
        modificationDate: Date?
    ) -> PhotoItem {
        PhotoItem(
            id: id,
            primaryURL: url,
            pairedURL: nil,
            captureDate: nil,
            cameraModel: nil,
            lensModel: nil,
            primaryModificationDate: modificationDate,
            fileSize: 1
        )
    }

    private func writeJPEG(
        width: Int,
        height: Int,
        to url: URL
    ) throws {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let data = bitmap.representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.2]
        ) else {
            throw NSError(domain: "ZoomTests", code: 2)
        }
        try data.write(to: url, options: .atomic)
    }

    private func waitForScrollableDocument(
        in scrollView: ActualSizeScrollView,
        differentFrom previous: CGSize? = nil
    ) async throws -> CGSize {
        for _ in 0..<200 {
            scrollView.layoutSubtreeIfNeeded()
            let size = scrollView.documentView?.frame.size ?? .zero
            let isDifferent = previous.map { size != $0 } ?? true
            if isDifferent,
               size.width > scrollView.contentSize.width,
               size.height > scrollView.contentSize.height {
                return size
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Actual-size document did not finish loading")
        throw NSError(domain: "ZoomTests", code: 3)
    }

    private func keyEvent(
        code: UInt16,
        characters: String = ""
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: code
        )!
    }
}
