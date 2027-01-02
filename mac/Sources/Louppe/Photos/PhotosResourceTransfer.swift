import Foundation
import Photos

/// Streams directly to a private file, with a byte budget and real PhotoKit
/// cancellation. The lock covers callbacks and cancellation, including a cancel
/// racing request-ID assignment or the final chunk. No whole-file Data buffer.
final class PhotosResourceTransfer: @unchecked Sendable {
    typealias Start = (@escaping @Sendable (Data) -> Void,
                                @escaping @Sendable ((any Error)?) -> Void) -> PHAssetResourceDataRequestID
    private let cancelRequest: @Sendable (PHAssetResourceDataRequestID) -> Void
    private let lock = NSLock()
    private let handle: FileHandle
    private let maximumBytes: Int64
    private var bytes: Int64 = 0
    private var requestID: PHAssetResourceDataRequestID?
    private var continuation: CheckedContinuation<Int64, any Error>?
    private var finished = false
    private var cancelled = false

    init(destination: URL, maximumBytes: Int64,
         cancelRequest: @escaping @Sendable (PHAssetResourceDataRequestID) -> Void = {
             PHAssetResourceManager.default().cancelDataRequest($0)
         }) throws {
        self.maximumBytes = maximumBytes
        self.cancelRequest = cancelRequest
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        self.handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func read(resource: PHAssetResource, allowNetwork: Bool,
              progress: @escaping @Sendable (Double) -> Void) async throws -> Int64 {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        options.progressHandler = { value in progress(value) }
        do {
            return try await read { receive, complete in
                PHAssetResourceManager.default().requestData(for: resource, options: options,
                    dataReceivedHandler: receive, completionHandler: complete)
            }
        } catch {
            let failure = error as NSError
            if failure.domain == PHPhotosErrorDomain,
               failure.code == PHPhotosError.Code.networkAccessRequired.rawValue {
                throw PhotosLibraryError.iCloudDownloadRequired
            }
            throw error
        }
    }

    func read(start: @escaping Start) async throws -> Int64 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldStart = lock.withLock {
                    self.continuation = continuation
                    return !cancelled
                }
                guard shouldStart else { finish(CancellationError()); return }
                let id = start({ [self] data in receive(data) }, { [self] error in finish(error) })
                let shouldCancel = lock.withLock { requestID = id; return cancelled }
                if shouldCancel { cancelRequest(id) }
            }
        } onCancel: { self.cancel() }
    }

    private func receive(_ data: Data) {
        let error: (any Error)? = lock.withLock {
            guard !finished else { return nil }
            guard Int64(data.count) <= maximumBytes - bytes else { return PhotosLibraryError.batchTooLarge }
            do { try handle.write(contentsOf: data); bytes += Int64(data.count); return nil }
            catch { return error }
        }
        if let error { finish(error); cancel() }
    }

    private func finish(_ error: (any Error)?) {
        let result: (CheckedContinuation<Int64, any Error>, Result<Int64, any Error>)? = lock.withLock {
            guard !finished, let continuation else { return nil }
            finished = true
            self.continuation = nil
            do {
                try handle.close()
                return (continuation, error.map { .failure($0) } ?? .success(bytes))
            } catch { return (continuation, .failure(error)) }
        }
        if let (continuation, outcome) = result { continuation.resume(with: outcome) }
    }

    private func cancel() {
        let id = lock.withLock { cancelled = true; return requestID }
        if let id { cancelRequest(id) }
        finish(CancellationError())
    }
}
