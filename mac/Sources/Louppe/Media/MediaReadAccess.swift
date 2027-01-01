import Foundation

/// A capability derived from the exact picker/bookmark URL, never a normalized
/// identity URL. Each executing reader starts and owns an independent scope.
struct MediaReadAccess: Sendable {
    let authorizedURL: URL
    let resourceAccess: SecurityScopedResourceAccess

    func begin() -> Token {
        Token(url: authorizedURL, access: resourceAccess)
    }

    final class Token: Sendable {
        private let url: URL
        private let access: SecurityScopedResourceAccess
        private let started: Bool

        fileprivate init(url: URL, access: SecurityScopedResourceAccess) {
            self.url = url
            self.access = access
            started = access.start(url)
        }

        deinit { if started { access.stop(url) } }
    }
}

/// One operation owns this lease from registration through synchronous worker
/// exit. A coalescing join may supply missing authority, but never clears it.
/// Neither cache identity nor a normalized source URL can create authority.
final class MediaOperationReadAccess: @unchecked Sendable {
    private let lock = NSLock()
    private var token: MediaReadAccess.Token?
    private var authority: MediaReadAccess?
    private var finished = false

    init(_ authority: MediaReadAccess?) { retainIfNeeded(authority) }

    func retainIfNeeded(_ authority: MediaReadAccess?) {
        lock.withLock {
            guard !finished, token == nil, let authority else { return }
            self.authority = authority
            token = authority.begin()
        }
    }

    var sourceAccess: MediaReadAccess? { lock.withLock { authority } }

    func finish() {
        let released = lock.withLock {
            finished = true
            let released = token
            token = nil
            return released
        }
        withExtendedLifetime(released) {}
    }
}
