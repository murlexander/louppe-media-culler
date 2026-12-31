import Foundation
import ImageIO

/// The first properties read of a RAW, one at a time in the whole app.
///
/// Apple's RAW engine (RawCamera 1821.60.8, macOS 27.3) keeps a list of the files it has open and
/// changes it without a lock when one of them is done. Two threads that open RAWs at the same
/// moment can break the list, and the app crashes. ImageIO opens a RAW there on the first read of
/// its properties and not again for them or for the camera's preview, so those stay outside.
enum RAWEngine {
    private static let turn = NSLock()
    /// A read this long is stuck, as on a drive that stopped answering. Waiting on would stop every other folder too.
    private static let patience: TimeInterval = 2

    static func properties(of source: CGImageSource, at index: Int = 0, _ options: CFDictionary? = nil,
                           isCancelled: () -> Bool = { false }) -> [CFString: Any]? {
        func read() -> [CFString: Any]? { CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any] }
        // The type comes from the file's first bytes; asking for it doesn't open the engine.
        guard (CGImageSourceGetType(source) as String?)?.hasSuffix("raw-image") == true else { return read() }
        let end = Date(timeIntervalSinceNow: patience)
        while !turn.lock(before: min(end, Date(timeIntervalSinceNow: 0.05))) {
            if isCancelled() { return nil }
            if end.timeIntervalSinceNow <= 0 { return read() }
        }
        defer { turn.unlock() }
        return isCancelled() ? nil : read()
    }
}
