import Foundation

enum AppBuildInfo {
    static let sourceCodeURL = URL(string: "https://github.com/murlexander/louppe-media-culler")!
    static let userGuideURL = sourceCodeURL.appendingPathComponent("blob/main/mac/Docs/USER_GUIDE.md")
    static let releaseHistoryURL = sourceCodeURL.appendingPathComponent("releases")
    static let contactURL = URL(string: "mailto:alex@louppe.eu")!
    static let privacyPolicyURL = URL(string: "https://louppe.eu/privacy/")!

    /// The privacy page's usage-counts block, in the
    /// app language: the site serves `/privacy/` in English and
    /// `/<code>/privacy/` for es, zh, hi, pt and ar.
    static func usageCountsPrivacyURL(language: String) -> URL {
        let code = language == "zh-Hans" ? "zh" : language
        let path = ["es", "zh", "hi", "pt", "ar"].contains(code) ? "\(code)/privacy/" : "privacy/"
        return URL(string: "https://louppe.eu/\(path)#usage-counts")!
    }
    #if !APP_STORE
    static let directTipURL = URL(string: "https://revolut.me/murlexander")!
    #endif

    static var versionDescription: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }

    static var isReviewBuild: Bool {
        Bundle.main.object(forInfoDictionaryKey: "LouppeReviewBuild") as? Bool == true
    }

    static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Louppe"
    }
}
