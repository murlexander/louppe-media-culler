import SwiftUI
import UIKit

/// Shares photos through the system's own sheet. The files are made first, so that the sheet opens only
/// with all of them, or with those he was told about. One share at a time.
@MainActor @Observable final class Sharing {
    enum Place { case grid, viewer }

    struct Progress: Equatable {
        var total: Int
        var done = 0.0
        /// It takes long enough to be shown.
        var isShown = false
    }

    private(set) var progress: Progress?

    @ObservationIgnored var maker = ShareMaker()
    /// Tests look at what would be shown instead of showing it.
    @ObservationIgnored var show: ((SharedFiles, URL) -> Void)?
    /// The sheet says that they went where he sent them.
    @ObservationIgnored var finished: () -> Void = {}
    /// How long files stay that AirDrop may still be sending.
    @ObservationIgnored var grace = Duration.seconds(30 * 60)
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var place = Place.grid
    @ObservationIgnored private var anchors: [Weak] = []

    private struct Weak { weak var view: UIView? }

    init(folder: URL = URL.temporaryDirectory.appending(path: "share")) {
        self.folder = folder
        // What a run of the app that was cut short left behind. A share that starts now has a folder of its own.
        let old = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        if !old.isEmpty { Task.detached { for one in old { try? FileManager.default.removeItem(at: one) } } }
    }

    func start(_ items: [ShareItem], from place: Place) {
        guard work == nil, !items.isEmpty else { return }
        self.place = place
        progress = Progress(total: items.count)
        let own = folder.appending(path: UUID().uuidString)
        work = Task {
            Awake.keep("share", true)
            let slow = Task { try await Task.sleep(for: .milliseconds(300)); progress?.isShown = true; say("Preparing \(items.count == 1 ? "it" : "\(items.count) photos") to share") }
            let made = try? await maker.make(items, in: own) { done in
                // Reports may come late and out of turn.
                if let now = self.progress?.done, done > now { self.progress?.done = done }
            }
            slow.cancel()
            Awake.keep("share", false)
            progress = nil
            // Until the sheet is up, another tap on Share must not bring a second one.
            defer { work = nil }
            guard let made, !Task.isCancelled else { return Self.remove(own) }
            if let show { show(made, own) } else if made.isWhole { await open(made.files, own) } else { await ask(made, own) }
        }
    }

    /// Once the files are made there is nothing left to cancel.
    func cancel() { if progress != nil { work?.cancel() } }

    /// He went away from where he asked for it.
    func leave(_ place: Place) { if self.place == place { cancel() } }

    private func say(_ words: String) { AccessibilityNotification.Announcement(words).post() }

    static func remove(_ folder: URL) { try? FileManager.default.removeItem(at: folder) }

    // MARK: On screen

    /// The buttons that a popover can point at.
    func anchor(_ view: UIView) {
        anchors.removeAll { $0.view == nil || $0.view === view }
        anchors.append(Weak(view: view))
    }

    private func open(_ files: [URL], _ folder: URL) async {
        let use = Use(), grace = grace
        let sheet = UIActivityViewController(activityItems: files.map { SharedFile($0, use) }, applicationActivities: nil)
        // They are in Photos already, or on a card, from where Import brings them and remembers it.
        sheet.excludedActivityTypes = [.saveToCameraRoll]
        sheet.completionWithItemsHandler = { [weak self, weak sheet] activity, isDone, _, _ in
            Task { @MainActor in
                if isDone { self?.finished() }
                // One way of sharing was given up, and the sheet may stand there for another.
                if activity != nil, !isDone {
                    try? await Task.sleep(for: .seconds(1))
                    if sheet?.presentingViewController != nil { return }
                }
                // AirDrop may go on after the sheet is closed.
                if !isDone, use.isAirDrop { try? await Task.sleep(for: grace) }
                Self.remove(folder)
            }
        }
        if !(await present(sheet)) { Self.remove(folder) }
    }

    private func ask(_ made: SharedFiles, _ folder: URL) async {
        let alert = UIAlertController(title: made.title, message: made.reasons, preferredStyle: .alert)
        if made.files.isEmpty {
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in Self.remove(folder) })
        } else {
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in Self.remove(folder) })
            let share = UIAlertAction(title: "Share \(made.files.count)", style: .default) { [weak self] _ in Task { await self?.open(made.files, folder) } }
            alert.addAction(share)
            alert.preferredAction = share
        }
        if !(await present(alert)) { Self.remove(folder) }
    }

    /// Over whatever he has open by now. While that is still sliding in or out, nothing else can come up.
    private func present(_ controller: UIViewController) async -> Bool {
        for _ in 0..<50 {
            let anchor = anchors.last { $0.view?.window != nil }?.view
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            var top = (anchor?.window ?? scenes.compactMap(\.keyWindow).first)?.rootViewController
            while let next = top?.presentedViewController { top = next }
            if top is UIActivityViewController { return false }
            if let top, !top.isBeingDismissed, !top.isBeingPresented, top.transitionCoordinator == nil {
                if !(controller is UIAlertController), let popover = controller.popoverPresentationController {
                    popover.sourceView = anchor ?? top.view
                    popover.sourceRect = anchor?.bounds ?? CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
                    popover.permittedArrowDirections = anchor == nil ? [] : .any
                }
                // Asked once: UIKit may take a moment before it says that it presents, and a second time ends the app.
                var isUp = false
                top.present(controller, animated: true) { isUp = true }
                for _ in 0..<300 {
                    if isUp || controller.presentingViewController != nil { return true }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return false
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// What the sheet asked for.
    private final class Use: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = false
        var isAirDrop: Bool { lock.withLock { asked } }
        func airDrop() { lock.withLock { asked = true } }
    }

    /// The address of a file, which also hears that AirDrop takes it.
    private nonisolated final class SharedFile: NSObject, UIActivityItemSource {
        private let file: URL, use: Use
        init(_ file: URL, _ use: Use) { (self.file, self.use) = (file, use) }

        func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { file }
        func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? {
            if type == .airDrop { use.airDrop() }
            return file
        }
    }
}

extension PocketModel {
    /// A photo on a card goes out from there. Once the card is unplugged, one that was imported is in Photos.
    func shareItem(_ id: String, _ pictures: CardPictures = .shared) -> ShareItem {
        guard CardPhoto.isOnCard(id) else { return .library(id) }
        if let origin = pictures.origin(id) { return .card(origin.shot.sharpest, origin.card, origin.queue) }
        return cards.importer.asset(of: id).map(ShareItem.library) ?? .gone
    }

    func share(_ ids: [String], from place: Sharing.Place) { sharing.start(ids.map { shareItem($0) }, from: place) }
}
