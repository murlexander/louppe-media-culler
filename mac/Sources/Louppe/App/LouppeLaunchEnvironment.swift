import Foundation

/// Background test launches neither activate the app nor remember folders.
enum LouppeLaunchEnvironment {
    static func isBackgroundLaunch(
        in environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        environment["LOUPPE_BACKGROUND_LAUNCH"] == "1"
    }
}
