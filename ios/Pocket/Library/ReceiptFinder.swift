import CoreGraphics
import Vision

/// A receipt is a photo of many lines of text, several of them ending in a price.
enum ReceiptFinder {
    static let fewestPrices = 4

    static func look(at image: CGImage) -> (isReceipt: Bool, prices: Int) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return (false, 0) }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let prices = lines.count { $0.contains(#/\d+\s?[.,]\s?\d{2}\D{0,4}$/#) }
        return (prices >= fewestPrices, prices)
    }
}
