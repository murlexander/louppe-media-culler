#if APP_STORE
import AppKit
import StoreKit

@MainActor
final class AppStoreReviewPrompt {
    enum Keys {
        // The stored names predate counting jobs other than Copy; keeping
        // them carries existing progress over.
        static let finishedJobs = "louppe.appStoreReview.successfulCopies"
        static let finishedJobDays = "louppe.appStoreReview.successfulCopyDays"
        static let lastRequestedVersion = "louppe.appStoreReview.lastRequestedVersion"
        static let lastRequestDate = "louppe.appStoreReview.lastRequestDate"
        /// Progress used to restart with each version; no longer read.
        static let obsoleteVersion = "louppe.appStoreReview.version"
    }

    private let defaults: UserDefaults
    private var pending = false
    private var requestTask: Task<Void, Never>?

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var policy: ReviewPromptPolicy {
        ReviewPromptPolicy(
            finishedJobs: min(max(defaults.integer(forKey: Keys.finishedJobs), 0), 3),
            finishedJobDays: Array((defaults.array(forKey: Keys.finishedJobDays) as? [Date] ?? []).prefix(2)),
            lastRequestedVersion: defaults.string(forKey: Keys.lastRequestedVersion),
            lastRequestDate: defaults.object(forKey: Keys.lastRequestDate) as? Date
        )
    }

    /// A request waits for the current job's panel to close.
    var isPending: Bool { pending }

    /// Called once for each worker-confirmed finished job. Jobs that don't
    /// count (`ReviewPromptJob.counts`) leave progress alone and drop a
    /// request still waiting.
    func recordCompletion(_ job: ReviewPromptJob, version: String, date: Date = .now) {
        requestTask?.cancel()
        var progress = policy
        pending = progress.record(job, version: version, date: date)
        defaults.set(progress.finishedJobs, forKey: Keys.finishedJobs)
        defaults.set(progress.finishedJobDays, forKey: Keys.finishedJobDays)
        defaults.removeObject(forKey: Keys.obsoleteVersion)
    }

    /// The job's own UI has closed (Export's sheet, Clean Up's progress).
    /// Try once after the window settles; if anything else needs attention,
    /// wait for a future finished job instead of presenting an unrelated
    /// prompt later.
    func jobDidSettle(store: SessionStore) {
        guard pending else { return }
        // A result panel is up or about to show: keep the request until it
        // closes (RootView calls again then).
        guard !store.hasStatusNotice else { return }
        pending = false
        requestTask?.cancel()
        let sourceFolder = store.sourceFolder
        guard NSApp.isActive, let window = NSApp.mainWindow else { return }
        requestTask = Task { @MainActor [weak self, weak store, weak window] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, let store, let window,
                  case .ready = store.phase,
                  store.sourceFolder == sourceFolder,
                  !store.isNewFileOperationBlocked,
                  !store.isSessionCommandPresentationActive,
                  NSApp.isActive, NSApp.mainWindow === window, NSApp.keyWindow === window,
                  NSApp.modalWindow == nil,
                  store.supportAsks.allows(.ratingRequest),
                  !NSApp.windows.contains(where: { $0.attachedSheet != nil || ($0.isVisible && $0.isSheet) }),
                  let controller = window.contentViewController,
                  let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  self.policy.isEligible(version: version, at: .now) else { return }
            // Persist before requesting, even if Apple suppresses its UI.
            self.defaults.set(version, forKey: Keys.lastRequestedVersion)
            self.defaults.set(Date.now, forKey: Keys.lastRequestDate)
            store.supportAsks.didShow(.ratingRequest)
            // The selected SDK exposes the NSViewController API from macOS 13;
            // Louppe's macOS 14 minimum needs no deprecated fallback.
            AppStore.requestReview(in: controller)
        }
    }
}
#endif
