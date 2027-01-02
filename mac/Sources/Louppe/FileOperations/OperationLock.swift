import Darwin
import Foundation

extension FileOperationJournal {
#if LOUPPE_TEST_SEAMS
    static func photosCleanupWaiterCountForTesting(directory: URL) throws -> Int {
        try OperationLock.photosCleanupWaiterCount(in: directory)
    }
#endif

    /// One process may own the operation root at a time. The system releases the
    /// lock after a crash, so launch recovery can then inspect the journals.
    final class OperationLock {
        // Only command workers may wait for this process's bounded cleanup.
        // Never wait on the main thread, another command, or another process.
        private final class CleanupArbitration: @unchecked Sendable {
            let condition = NSCondition()
            var owners: [Data: pthread_t] = [:]
            var waiters: [Data: Int] = [:]
        }
        private static let arbitration = CleanupArbitration()
        private var descriptor: Int32
        private let cleanupKey: Data?

        private init(descriptor: Int32, cleanupKey: Data?) {
            self.descriptor = descriptor
            self.cleanupKey = cleanupKey
        }

        static func acquire(in root: URL, photosCleanup: Bool = false) throws -> OperationLock {
            let key = try validatedPathBytes(for: resolvingSymlinksExactly(root))
            let state = arbitration
            state.condition.lock()
            defer { state.condition.unlock() }
            if photosCleanup {
                // A pending command gets the next chunk boundary. Do not spin
                // or wait here: the operation may need the Photos service actor.
                guard state.waiters[key, default: 0] == 0 else { throw JournalError.operationInUse }
            } else if let owner = state.owners[key], !Thread.isMainThread,
                      pthread_equal(owner, pthread_self()) == 0 {
                state.waiters[key, default: 0] += 1
                defer {
                    state.waiters[key, default: 0] -= 1
                    if state.waiters[key] == 0 { state.waiters[key] = nil }
                }
                while state.owners[key] != nil { state.condition.wait() }
            }
            let path = root.appendingPathComponent(".operation.lock").path
            var descriptor: Int32
            repeat {
                descriptor = Darwin.open(
                    path,
                    O_CREAT | O_RDWR | O_CLOEXEC | O_EXLOCK | O_NONBLOCK
                        | O_NOFOLLOW,
                    mode_t(0o600)
                )
            } while descriptor < 0 && errno == EINTR
            guard descriptor >= 0 else {
                let code = errno
                if code == EWOULDBLOCK || code == EAGAIN {
                    throw JournalError.operationInUse
                }
                throw JournalError.cannotLockOperations(code)
            }
            var info = Darwin.stat()
            var status: Int32
            repeat {
                status = Darwin.fstat(descriptor, &info)
            } while status != 0 && errno == EINTR
            guard status == 0,
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  info.st_nlink == 1 else {
                let code = status == 0 ? EFTYPE : errno
                Darwin.close(descriptor)
                throw JournalError.cannotLockOperations(code)
            }
            if photosCleanup { state.owners[key] = pthread_self() }
            return OperationLock(descriptor: descriptor, cleanupKey: photosCleanup ? key : nil)
        }

#if LOUPPE_TEST_SEAMS
        static func photosCleanupWaiterCount(in root: URL) throws -> Int {
            let key = try validatedPathBytes(for: resolvingSymlinksExactly(root))
            let state = arbitration
            state.condition.lock()
            defer { state.condition.unlock() }
            return state.waiters[key, default: 0]
        }
#endif

        func release() {
            let state = Self.arbitration
            state.condition.lock()
            defer { state.condition.unlock() }
            guard descriptor >= 0 else { return }
            Darwin.close(descriptor)
            descriptor = -1
            if let cleanupKey {
                state.owners[cleanupKey] = nil
                state.condition.broadcast()
            }
        }

        deinit {
            release()
        }
    }
}
