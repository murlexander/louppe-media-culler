import Foundation
@testable import Louppe

extension SecurityScopedFolderBookmarks {
    /// What a launch does with the stored recents, one after another.
    static func load(from defaults: UserDefaults, operations: Operations,
                     environment: [String: String] = [:]) -> [URL] {
        var recents = Recents(from: defaults)
        for entry in recents.unlisted { recents.apply(resolve(entry, operations: operations)) }
        recents.store(to: defaults, environment: environment)
        return recents.folders
    }

    /// Opens one folder on top of the stored recents, none of which resolved.
    static func open(_ url: URL, in defaults: UserDefaults, operations: Operations,
                     environment: [String: String] = [:]) {
        var recents = Recents(from: defaults)
        recents.open(url, operations: operations)
        recents.store(to: defaults, environment: environment)
    }
}
