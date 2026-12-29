import Foundation
import OSLog

// Anonymous usage counts: six events, each sent at most once per install
// and only while the photographer has chosen Share. Milestones are recorded
// locally either way; nothing leaves the Mac before Share.

enum UsageCountsEvent: String, Codable, CaseIterable, Sendable {
    /// The photographer chose Share for the first time.
    case optedIn = "opted_in"
    /// The first Yes or No they applied.
    case firstMark = "first_mark"
    /// A Yes or No on a later calendar day, 12 hours to 30 days after the first.
    case secondDay = "second_day"
    /// The first job that finished cleanly, such as Copy or Clean Up.
    case firstFinish = "first_finish"
    /// The first time photos opened from a camera or its card.
    case firstCamera = "first_camera"
    /// The first time photos opened from Apple Photos.
    case firstPhotos = "first_photos"
}

enum UsageCountsChannel: String, Codable, Sendable {
    case store, direct

    static var current: Self {
        #if APP_STORE
        .store
        #else
        .direct
        #endif
    }
}

enum UsageCountsConsent: String, Codable, Sendable {
    case unanswered, share, dontShare
}

/// The whole request body. Nothing else is sent: no version, device, locale,
/// folder, file or count.
struct UsageCountsPayload: Codable, Equatable, Sendable {
    let event: UsageCountsEvent
    let channel: UsageCountsChannel
    /// `YYYY-Www` (UTC ISO week) or `existing`.
    let cohort: String

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }
}

enum UsageCountsCohort {
    static let existing = "existing"

    /// The UTC ISO-8601 week, such as `2026-W50`.
    static func isoWeek(of date: Date) -> String {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let components = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return String(format: "%04d-W%02d", components.yearForWeekOfYear!, components.weekOfYear!)
    }
}

/// Local milestones, consent and what was sent. Pure, so every rule is tested
/// without a network or a clock.
struct UsageCountsState: Codable, Equatable {
    struct Milestone: Codable, Equatable {
        var date: Date
        /// Frozen when the milestone happens.
        var channel: UsageCountsChannel
    }

    /// `second_day` must come at least this long after the first mark,
    static let secondDayMinimumDelay: TimeInterval = 12 * 3_600
    /// and no later than this.
    static let secondDayWindow: TimeInterval = 30 * 86_400

    var consent: UsageCountsConsent = .unanswered
    /// Decided once, at the first launch of a version that counts, before any
    /// folder opens. Nil until then.
    var isExistingInstall: Bool?
    var optIn: Milestone?
    var firstMark: Milestone?
    var secondDay: Date?
    var firstFinish: Milestone?
    var firstCamera: Milestone?
    var firstPhotos: Milestone?
    var sent: Set<UsageCountsEvent> = []
    /// Refused by the server (HTTP 400 or 405): never tried again. The next
    /// event in the order may still go.
    var refused: Set<UsageCountsEvent> = []

    /// Share records the opt-in once; a later Don't Share and Share again
    /// keeps the first.
    mutating func choose(_ consent: UsageCountsConsent, at date: Date, channel: UsageCountsChannel) {
        self.consent = consent
        if consent == .share, optIn == nil {
            optIn = Milestone(date: date, channel: channel)
        }
    }

    /// A Yes or No the photographer applied. Returns the milestone it
    /// recorded, if any.
    mutating func recordMark(at date: Date, channel: UsageCountsChannel, calendar: Calendar) -> UsageCountsEvent? {
        guard let first = firstMark else {
            firstMark = Milestone(date: date, channel: channel)
            return .firstMark
        }
        guard secondDay == nil, Self.isSecondDay(date, after: first.date, calendar: calendar) else { return nil }
        secondDay = date
        return .secondDay
    }

    /// The first finished job, camera or Apple Photos. Returns whether it is new.
    mutating func recordFirst(_ milestone: WritableKeyPath<Self, Milestone?>, at date: Date, channel: UsageCountsChannel) -> Bool {
        guard self[keyPath: milestone] == nil else { return false }
        self[keyPath: milestone] = Milestone(date: date, channel: channel)
        return true
    }

    /// A later local calendar day, at least 12 hours and at most 30 days
    /// after the first mark. A clock set back never qualifies.
    static func isSecondDay(_ date: Date, after first: Date, calendar: Calendar) -> Bool {
        let elapsed = date.timeIntervalSince(first)
        return elapsed >= secondDayMinimumDelay && elapsed <= secondDayWindow
            && calendar.startOfDay(for: date) > calendar.startOfDay(for: first)
    }

    /// The next event to send: `opted_in` before all others, then what has
    /// happened, in the order of the cases. `second_day` always has a
    /// `first_mark` before it.
    /// Milestones recorded while sharing was off go once it is on, however
    /// long ago they happened; `second_day` was already bounded when it was
    /// recorded.
    func nextEventToSend() -> UsageCountsEvent? {
        guard consent == .share, isExistingInstall != nil, optIn != nil else { return nil }
        return UsageCountsEvent.allCases.first { isRecorded($0) && !isFinished($0) }
    }

    private func isRecorded(_ event: UsageCountsEvent) -> Bool {
        event == .secondDay ? secondDay != nil : milestone(for: event) != nil
    }

    /// The milestone whose week and channel the event carries.
    private func milestone(for event: UsageCountsEvent) -> Milestone? {
        switch event {
        case .optedIn: optIn
        case .firstMark, .secondDay: firstMark
        case .firstFinish: firstFinish
        case .firstCamera: firstCamera
        case .firstPhotos: firstPhotos
        }
    }

    /// Delivered, or refused for good.
    private func isFinished(_ event: UsageCountsEvent) -> Bool {
        sent.contains(event) || refused.contains(event)
    }

    /// Every event carries the week it happened, except `second_day`, which
    /// carries the first mark's. Existing installs use `existing`.
    func payload(for event: UsageCountsEvent) -> UsageCountsPayload? {
        guard let isExistingInstall, let milestone = milestone(for: event) else { return nil }
        return UsageCountsPayload(
            event: event, channel: milestone.channel,
            cohort: isExistingInstall ? UsageCountsCohort.existing : UsageCountsCohort.isoWeek(of: milestone.date))
    }
}

/// What makes an install "existing": any trace of earlier use, read without
/// resolving bookmarks or reading decisions.
enum UsageCountsInstallSignals {
    static let quickStartKey = "louppe.showQuickStart"
    static let appStoreReviewKeyPrefix = "louppe.appStoreReview."

    static func isExistingInstall(
        defaults: UserDefaults,
        photosReviewDirectory: URL = PhotosReviewDecisions.defaultDirectory,
        sessionBackupDirectory: URL = SessionPersistence.defaultBackupDirectory,
        fileManager: FileManager = .default
    ) -> Bool {
        if SecurityScopedFolderBookmarks.hasStoredRecents(in: defaults) { return true }
        if fileManager.fileExists(atPath: photosReviewDirectory.path) { return true }
        let stored = defaults.dictionaryRepresentation()
        if stored[quickStartKey] != nil { return true }
        if stored.keys.contains(where: { $0.hasPrefix(appStoreReviewKeyPrefix) }) { return true }
        let backups = (try? fileManager.contentsOfDirectory(atPath: sessionBackupDirectory.path)) ?? []
        return !backups.isEmpty
    }
}

/// A card keeps its photos in a DCIM folder, wherever on it the person opened.
enum UsageCountsCard {
    static func holds(_ file: URL) -> Bool {
        let parts = file.pathComponents
        return parts.count > 3 && parts[1] == "Volumes" && parts.contains { $0.uppercased() == "DCIM" }
    }
}

/// Only production direct and Store builds send. Debug builds, tests,
/// review builds, captures and background launch checks never do.
enum UsageCountsTransmission {
    static func isPermitted(isDebugBuild: Bool, isReviewBuild: Bool, isTestHost: Bool,
                            environment: [String: String]) -> Bool {
        !isDebugBuild && !isReviewBuild && !isTestHost
            && !LouppeLaunchEnvironment.isBackgroundLaunch(in: environment)
            && !environment.keys.contains(where: { $0.hasPrefix("LOUPPE_CAPTURE_") })
            && environment["XCTestConfigurationFilePath"] == nil
    }

    static var isPermittedInThisProcess: Bool {
        #if DEBUG
        let isDebugBuild = true
        #else
        let isDebugBuild = false
        #endif
        return isPermitted(isDebugBuild: isDebugBuild, isReviewBuild: AppBuildInfo.isReviewBuild,
                           isTestHost: RebuildableCacheLocation.isTestHost,
                           environment: ProcessInfo.processInfo.environment)
    }

    /// Nil where sending is not permitted; milestones are still recorded.
    static func liveSender() -> (any UsageCountsSending)? {
        isPermittedInThisProcess ? URLSessionUsageCountsSender() : nil
    }
}

enum UsageCountsDelivery: Equatable, Sendable {
    /// HTTP 2xx: counted.
    case delivered
    /// HTTP 400 (bad body) or 405 (wrong method): this request will never
    /// be accepted.
    case refused(status: Int)
    /// Anything else (403, 404, 429, 5xx, no response, no network): try
    /// at the next launch.
    case retryLater

    init(status: Int) {
        switch status {
        case 200..<300: self = .delivered
        case 400, 405: self = .refused(status: status)
        default: self = .retryLater
        }
    }
}

protocol UsageCountsSending: Sendable {
    func send(_ payload: UsageCountsPayload) async -> UsageCountsDelivery
}

/// One POST per event: ephemeral session, no cookies or cache, 10 seconds,
/// a fixed user agent so the request carries no app or system version, and a
/// fixed language because URLSession otherwise adds the Mac's languages.
struct URLSessionUsageCountsSender: UsageCountsSending {
    static let endpoint = URL(string: "https://louppe-counts.alex-markin.com/v1/count")!
    static let timeout: TimeInterval = 10

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = Self.timeout
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    static func request(for payload: UsageCountsPayload) throws -> URLRequest {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Louppe", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.httpBody = try payload.encoded()
        return request
    }

    func send(_ payload: UsageCountsPayload) async -> UsageCountsDelivery {
        do {
            let (_, response) = try await session.data(for: Self.request(for: payload))
            guard let status = (response as? HTTPURLResponse)?.statusCode else { return .retryLater }
            return UsageCountsDelivery(status: status)
        } catch {
            return .retryLater
        }
    }
}

/// Owns consent, local milestones and sending. Sends when a milestone
/// happens and once per launch for anything still pending; a failure waits
/// for the next of those, with no retry loop.
@MainActor
final class UsageCounts: ObservableObject {
    static let stateKey = "louppe.usageCounts.state"
    private static let logger = Logger(subsystem: "com.alexandermarkin.louppe", category: "UsageCounts")

    @Published private(set) var state: UsageCountsState
    /// Launch classification has run; marks are recorded only after it, so
    /// test and capture stores never record or send.
    @Published private(set) var isPrepared = false

    private let defaults: UserDefaults
    private let sender: (any UsageCountsSending)?
    private let now: @MainActor () -> Date
    private let calendar: Calendar
    private let channel: UsageCountsChannel
    private var sendTask: Task<Void, Never>?
    private var sendGeneration = 0

    init(defaults: UserDefaults, sender: (any UsageCountsSending)?, now: @escaping @MainActor () -> Date = { Date() },
         calendar: Calendar = .current, channel: UsageCountsChannel = .current) {
        self.defaults = defaults
        self.sender = sender
        self.now = now
        self.calendar = calendar
        self.channel = channel
        state = defaults.data(forKey: Self.stateKey)
            .flatMap { try? JSONDecoder().decode(UsageCountsState.self, from: $0) } ?? UsageCountsState()
    }

    var consent: UsageCountsConsent { state.consent }

    /// Welcome offers the choice until it is answered here or in Settings.
    var needsConsentChoice: Bool { isPrepared && state.consent == .unanswered }

    /// Once per launch, before any folder opens: classify the install the
    /// first time, then try anything pending.
    func prepareForLaunch(isExistingInstall: () -> Bool) {
        guard !isPrepared else { return }
        isPrepared = true
        if state.isExistingInstall == nil {
            state.isExistingInstall = isExistingInstall()
            save()
        }
        sendPending()
    }

    /// Share sends `opted_in` and any marks still in their window. Don't
    /// Share stops sending at once and drops a request in flight.
    func choose(_ consent: UsageCountsConsent) {
        state.choose(consent, at: now(), channel: channel)
        save()
        if consent == .share {
            sendPending()
        } else {
            cancelSending()
        }
    }

    /// A Yes or No the photographer applied by key, click, batch or Photos
    /// review. Restored, merged, imported and undone decisions never call this.
    func recordUserMark() {
        // Publishes only when a milestone is recorded, not on every Yes or No.
        var updated = state
        guard isPrepared, updated.recordMark(at: now(), channel: channel, calendar: calendar) != nil else { return }
        state = updated
        save()
        sendPending()
    }

    /// The first finished job, camera or card, or Apple Photos.
    func recordFirst(_ milestone: WritableKeyPath<UsageCountsState, UsageCountsState.Milestone?>) {
        var updated = state
        guard isPrepared, updated.recordFirst(milestone, at: now(), channel: channel) else { return }
        state = updated
        save()
        sendPending()
    }

    private func sendPending() {
        guard sendTask == nil, let sender, state.nextEventToSend() != nil else { return }
        sendGeneration += 1
        let generation = sendGeneration
        sendTask = Task { [weak self] in
            while let self, let event = self.state.nextEventToSend(),
                  let payload = self.state.payload(for: event) {
                let delivery = await sender.send(payload)
                // Don't Share while this was in flight: drop the result.
                guard generation == self.sendGeneration else { return }
                switch delivery {
                case .delivered:
                    self.state.sent.insert(event)
                    self.save()
                    continue
                case .refused(let status):
                    // Recorded, so it is logged once and never sent again.
                    Self.logger.error("Usage count \(event.rawValue, privacy: .public) refused with HTTP \(status, privacy: .public)")
                    self.state.refused.insert(event)
                    self.save()
                    continue
                case .retryLater:
                    break
                }
                break
            }
            if let self, generation == self.sendGeneration { self.sendTask = nil }
        }
    }

    private func cancelSending() {
        sendTask?.cancel()
        sendTask = nil
        sendGeneration += 1
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.stateKey)
    }

    #if LOUPPE_TEST_SEAMS
    /// Waits for the send in flight, if any.
    func waitForSendingForTesting() async {
        await sendTask?.value
    }
    #endif
}
