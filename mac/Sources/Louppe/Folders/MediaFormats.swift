import Foundation
import UniformTypeIdentifiers

/// Which extensions are photos, RAW, video, audio and text.
extension FolderScanner {
    /// Camera RAW formats macOS's ImageIO can decode (verified against
    /// CGImageSourceCopyTypeIdentifiers on this machine).
    static let rawExtensions: Set<String> = [
        "nef", "nrw",               // Nikon
        "raf",                      // Fujifilm
        "dng",                      // Adobe / many cameras
        "cr2", "cr3", "crw",        // Canon
        "arw", "sr2", "srf",        // Sony
        "orf",                      // Olympus
        "rw2", "raw",               // Panasonic / Leica
        "pef",                      // Pentax
        "srw",                      // Samsung
        "3fr", "fff",               // Hasselblad
        "dcr",                      // Kodak
        "mos",                      // Leaf
        "iiq",                      // Phase One
        "mrw",                      // Konica Minolta
        "erf",                      // Epson
        "rwl",                      // Leica
    ]

    /// Same-stem files a RAW pairs with, in order of preference: JPEG, then
    /// HEIF (Canon and Sony write `.hif`), then JPEG XL. Only the first tier
    /// present in a stem group may pair; while a camera's RAW + JPEG + HEIF
    /// all exist, the JPEG pairs and the HEIF stays independent. A JPEG may
    /// sit anywhere in the opened folder (cameras that write RAW and JPEG to
    /// separate cards); HEIF and JPEG XL count only in the RAW's own folder,
    /// because phones reuse camera names such as `IMG_1234.HEIC`.
    static let rawCompanionExtensionTiers: [Set<String>] = [
        ["jpg", "jpeg"],
        ["heic", "heif", "hif"],
        ["jxl"],
    ]

    /// The preference tier of a RAW companion extension (0 is JPEG), or nil.
    static func rawCompanionTier(_ ext: String) -> Int? {
        let lowered = ext.lowercased()
        return rawCompanionExtensionTiers.firstIndex { $0.contains(lowered) }
    }

    static func isRAWCompanionExtension(_ ext: String) -> Bool {
        rawCompanionTier(ext) != nil
    }

    /// Types we can actually decode and preview: RAWs above, plus the
    /// still-image formats ImageIO handles.
    static let supportedExtensions: Set<String> = rawExtensions.union([
        "jpg", "jpeg", "tif", "tiff",
        "png", "gif", "bmp", "heic", "heif", "hif",
        "webp", "avif", "jxl", "jp2", "psd", "tga", "ico",
    ])

    /// Movie extensions commonly found on cameras, phones, drones, and web
    /// downloads. `isVideoExtension` also asks Uniform Type Identifiers, so
    /// formats added by macOS media extensions are discovered automatically.
    static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "avi", "mkv", "mpg", "mpeg", "wmv", "flv",
        "webm", "3gp", "3g2", "mts", "m2ts", "m2v", "hevc", "insv",
    ]

    /// Common sound recordings and audio exports. `isAudioExtension` also
    /// consults Uniform Type Identifiers so formats supplied by macOS media
    /// extensions appear without a Louppe update.
    static let audioExtensions: Set<String> = [
        "aac", "aif", "aiff", "alac", "amr", "caf", "flac", "m4a", "m4b",
        "mp3", "oga", "ogg", "opus", "wav", "wma",
    ]

    /// Explicit document formats; XMP remains a metadata companion, never a review item.
    static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "xml", "json", "csv", "tsv",
        "log", "yaml", "yml",
    ]

    static func isTextExtension(_ ext: String) -> Bool {
        textExtensions.contains(ext.lowercased())
    }

    /// Visual files we recognise but can't preview — RAW formats ImageIO
    /// doesn't decode. They show up in the session as a grey
    /// "file isn't supported" placeholder instead of being silently dropped.
    static let unsupportedVisualExtensions: Set<String> = [
        // RAW formats ImageIO can't decode
        "x3f", "kdc", "mef", "gpr",
    ]

    /// Everything we surface in a session — previewable or placeholder.
    static let recognizedExtensions: Set<String> = supportedExtensions
        .union(unsupportedVisualExtensions)
        .union(videoExtensions)
        .union(audioExtensions)
        .union(textExtensions)

    static func isVideoExtension(_ ext: String) -> Bool {
        isVideoExtension(lowercased: ext.lowercased())
    }

    private static func isVideoExtension(lowercased normalized: String) -> Bool {
        if videoExtensions.contains(normalized) { return true }
        // Known still-image formats never need a Uniform Type Identifier
        // lookup. Pairing and metadata construction ask this repeatedly, so
        // keep their common photo path to two in-memory Set lookups.
        if supportedExtensions.contains(normalized)
            || unsupportedVisualExtensions.contains(normalized)
            || audioExtensions.contains(normalized)
            || textExtensions.contains(normalized) {
            return false
        }
        return UTType(filenameExtension: normalized)?.conforms(to: .movie) == true
    }

    static func isAudioExtension(_ ext: String) -> Bool {
        isAudioExtension(lowercased: ext.lowercased())
    }

    private static func isAudioExtension(lowercased normalized: String) -> Bool {
        if audioExtensions.contains(normalized) { return true }
        if supportedExtensions.contains(normalized)
            || unsupportedVisualExtensions.contains(normalized)
            || videoExtensions.contains(normalized)
            || textExtensions.contains(normalized) {
            return false
        }
        guard let type = UTType(filenameExtension: normalized) else {
            return false
        }
        return type.conforms(to: .audio) && !type.conforms(to: .movie)
    }

    static func mediaKind(ofExtension lowercased: String) -> MediaKind {
        if textExtensions.contains(lowercased) { return .text }
        if isVideoExtension(lowercased: lowercased) { return .video }
        return isAudioExtension(lowercased: lowercased) ? .audio : .photo
    }

    static func isRecognizedExtension(_ ext: String) -> Bool {
        recognizedExtensions.contains(ext.lowercased())
            || isVideoExtension(ext)
            || isAudioExtension(ext)
    }
}
