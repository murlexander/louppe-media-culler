import AppKit
import SwiftUI

/// Where the macOS share menu opens.
enum SharePickerAnchor {
    /// The pressed button.
    case view(ShareAnchor)
    /// The pointer, for context menus. Captured when the row is chosen.
    case pointer(NSPoint)
    /// Below the toolbar's trailing end, for the File menu and Command Palette.
    case window

    @MainActor
    func resolve(in window: NSWindow? = NSApp.mainWindow) -> (view: NSView, rect: NSRect)? {
        if case .view(let anchor) = self {
            guard let view = anchor.view, view.window != nil else { return nil }
            return (view, view.bounds)
        }
        guard let window, let content = window.contentView else { return nil }
        let point: NSPoint
        if case .pointer(let screenPoint) = self {
            point = window.convertPoint(fromScreen: screenPoint)
        } else {
            point = NSPoint(x: window.contentLayoutRect.maxX - 28, y: window.contentLayoutRect.maxY)
        }
        let local = content.convert(point, from: nil)
        let bounds = content.bounds.insetBy(dx: 1, dy: 1)
        return (content, NSRect(x: min(max(local.x, bounds.minX), bounds.maxX),
                                y: min(max(local.y, bounds.minY), bounds.maxY), width: 1, height: 1))
    }
}

extension OriginalFileTargets {
    /// What JPEG Only sends: a RAW+JPEG pair's JPEG alone. A RAW without a
    /// companion is sent.
    var withoutPairedRAWs: OriginalFileTargets {
        func isRAW(_ file: OriginalFileTarget) -> Bool {
            FolderScanner.rawExtensions.contains(file.url.pathExtension.lowercased())
        }
        let viewable = Set(files.lazy.filter { !isRAW($0) }.map(\.itemIndex))
        return OriginalFileTargets(files: files.filter { !isRAW($0) || !viewable.contains($0.itemIndex) },
                                   leaderFileIndex: 0)
    }
}

/// The AppKit view behind a SwiftUI Share button.
@MainActor
final class ShareAnchor {
    fileprivate(set) weak var view: NSView?
    /// False once the button's sheet has closed, also when a new one is open.
    var isInWindow: Bool { view?.window != nil }
}

struct ShareAnchorView: NSViewRepresentable {
    let anchor: ShareAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.setAccessibilityElement(false)
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

/// Offers originals to the macOS share menu (AirDrop, Messages, Mail and
/// others). Louppe resolves the files as drag-out and Open With do, sends the
/// RAW of a RAW+JPEG pair only when asked to, and never copies, moves or
/// changes them.
@MainActor
enum OriginalFilesSharer {
    struct Request {
        let urls: [URL]
        let anchor: SharePickerAnchor
        /// The menu closed; false when nothing was chosen.
        let didChoose: @MainActor (Bool) -> Void
        /// The chosen service ended; nil when it sent the files.
        let didFinish: @MainActor ((any Error)?) -> Void
    }

    /// Shows the menu and returns whether it could. Tests replace it, so they
    /// never open a share menu.
    static var present: @MainActor (Request) -> Bool = presentLive
    /// One per share still open or being sent, so each can report its own end.
    private static var active: [SharePresentation] = []
    /// The running file check. A newer share replaces it, so a drive that
    /// doesn't answer holds back only its own files.
    private static var checking: OriginalFileSweepCancellation?
    /// Checks per drive that haven't ended, also replaced ones. Each keeps a
    /// thread until its drive answers, so a drive gets two and the next waits.
    private(set) static var unanswered: [String: Int] = [:]
    /// How long the originals' drive may be silent before Louppe says so.
    static var patience: Duration = .seconds(20)
    /// Tests replace it to stand in for a drive that doesn't answer.
    static var existing: @Sendable (OriginalFileTargets, OriginalFileSweepCancellation) -> OriginalFileTargets? = { targets, check in
        targets.existing(isCancelled: { check.isCancelled })
    }

    /// File, tile and Gallery menus and the Command Palette.
    static func share(_ origin: OriginalFilesOrigin, includesPairedRAWs: Bool = false,
                      from anchor: SharePickerAnchor, store: SessionStore) {
        guard store.admitsHandOff(origin) else { return }
        share(store.originalFileTargets(for: origin), includesPairedRAWs: includesPairedRAWs, from: anchor, store: store,
              canPresent: { !$0.isSessionCommandPresentationActive },
              report: { [weak store] in store?.originalHandoffAlert = $0 })
    }

    /// Files are checked off-main first. Missing or replaced originals are
    /// left out and reported once the menu closes. `didShare` runs only when
    /// nothing was left out, so it can't close a sheet over that report.
    static func share(_ targets: OriginalFileTargets?, includesPairedRAWs: Bool = false,
                      from anchor: SharePickerAnchor, store: SessionStore,
                      canPresent: @escaping @MainActor (SessionStore) -> Bool,
                      report: @escaping @MainActor (OriginalHandoffAlert) -> Void,
                      didShare: @escaping @MainActor () -> Void = {}) {
        let title = L10n.text("Share")
        let unavailable = OriginalHandoffAlert(title: title, message: L10n.text(
            "The originals are missing or changed since Louppe scanned them. Rescan the folder or reconnect its drive, then try again."))
        let silent = OriginalHandoffAlert(title: title, message: L10n.text(
            "The drive with these originals isn’t responding. Reconnect it, then try again."))
        guard let targets = includesPairedRAWs ? targets : targets?.withoutPairedRAWs else { return report(unavailable) }
        checking?.cancel()
        let check = OriginalFileSweepCancellation()
        checking = check
        let existing = existing
        let drive = targets.urls.first.map { $0.pathComponents.starts(with: ["/", "Volumes"]) ? $0.pathComponents.prefix(3).joined(separator: "/") : "" } ?? ""
        let token = store.mediaReadAccess?.begin()
        let session = store.originalHandoffSession
        let deadline = Task { @MainActor [weak store] in
            while check.lastSign.duration(to: .now) < patience {
                try await Task.sleep(until: check.lastSign + patience, clock: .continuous)
            }
            guard checking === check else { return }
            check.cancel()
            checking = nil
            guard let store, store.isCurrentOriginalHandoffSession(session), canPresent(store) else { return }
            report(silent)
        }
        Task { @MainActor [weak store] in
            while unanswered[drive, default: 0] >= 2, checking === check { try? await Task.sleep(for: .milliseconds(50)) }
            guard checking === check else { return deadline.cancel() }
            unanswered[drive, default: 0] += 1
            let present = await withCheckedContinuation { continuation in
                // Not one of Swift's few threads: a silent drive would keep it.
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: withExtendedLifetime(token) { existing(targets, check) })
                }
            }
            unanswered[drive, default: 0] -= 1
            deadline.cancel()
            // A newer share or the deadline took over.
            guard checking === check else { return }
            checking = nil
            guard let store, store.isCurrentOriginalHandoffSession(session), canPresent(store) else { return }
            guard let present else { return report(unavailable) }
            let missing = targets.files.count - present.files.count
            _ = Self.present(Request(urls: present.urls, anchor: anchor, didChoose: { chose in
                guard missing > 0 else { return }
                report(OriginalHandoffAlert(title: title, message: L10n.plural(
                    "%lld originals are missing or changed since Louppe scanned them, so they weren't shared. Rescan the folder or reconnect its drive.",
                    missing)))
            }, didFinish: { error in
                // The chosen app may still be reading until here.
                withExtendedLifetime(token) {}
                guard let error else {
                    if missing == 0 { didShare() }
                    return
                }
                let cancelled = (error as NSError).domain == NSCocoaErrorDomain
                    && (error as NSError).code == NSUserCancelledError
                if !cancelled { report(OriginalHandoffAlert(title: title, message: error.localizedDescription)) }
            }))
        }
    }

    private static func presentLive(_ request: Request) -> Bool {
        guard let (view, rect) = request.anchor.resolve() else { return false }
        let presentation = SharePresentation(request: request, window: view.window)
        active.append(presentation)
        presentation.picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
        return true
    }

    fileprivate static func end(_ presentation: SharePresentation) {
        active.removeAll { $0 === presentation }
    }
}

/// Keeps the picker, its files' read access and the delegate alive until the
/// chosen service ends.
@MainActor
private final class SharePresentation: NSObject, @MainActor NSSharingServicePickerDelegate,
                                       @MainActor NSSharingServiceDelegate {
    let picker: NSSharingServicePicker
    private let request: OriginalFilesSharer.Request
    private weak var window: NSWindow?

    init(request: OriginalFilesSharer.Request, window: NSWindow?) {
        picker = NSSharingServicePicker(items: request.urls)
        self.request = request
        self.window = window
        super.init()
        picker.delegate = self
    }

    func sharingServicePicker(_ picker: NSSharingServicePicker,
                              delegateFor service: NSSharingService) -> (any NSSharingServiceDelegate)? { self }

    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        request.didChoose(service != nil)
        if service == nil { OriginalFilesSharer.end(self) }
    }

    func sharingService(_ service: NSSharingService, sourceWindowForShareItems items: [Any],
                        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        window
    }

    func sharingService(_ service: NSSharingService, didShareItems items: [Any]) {
        request.didFinish(nil)
        OriginalFilesSharer.end(self)
    }

    func sharingService(_ service: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        request.didFinish(error)
        OriginalFilesSharer.end(self)
    }
}

/// **Share…**, or with RAW+JPEG pairs a menu that asks which files to send.
struct ShareChoice: View {
    let hasPairs: Bool
    /// Whether the RAWs of pairs go too.
    let share: (Bool) -> Void

    var body: some View {
        if hasPairs {
            Menu(L10n.text("Share")) {
                Button(L10n.text("JPEG Only…")) { share(false) }
                Button(L10n.text("RAW + JPEG…")) { share(true) }
            }
        } else {
            Button(L10n.text("Share…")) { share(false) }
        }
    }
}

/// Share in the File menu, tile context menus and the Gallery photo's
/// context menu.
struct ShareOriginalsButton: View {
    @ObservedObject var store: SessionStore
    let origin: OriginalFilesOrigin

    var body: some View {
        ShareChoice(hasPairs: store.mayHandOffPairs(origin)) { includesPairedRAWs in
            let anchor: SharePickerAnchor = origin == .selection ? .window : .pointer(NSEvent.mouseLocation)
            OriginalFilesSharer.share(origin, includesPairedRAWs: includesPairedRAWs, from: anchor, store: store)
        }
        .disabled(!store.canHandOffOriginals(origin))
    }
}
