import CoreGraphics
import Vision

/// Finds receipts, and would rather miss one than take a sign, a menu or a timetable for one: a
/// photo hidden by mistake is worse than a receipt in the grid.
///
/// Several prices alone prove nothing. A receipt also has a line that says "total" with an amount
/// on it, below other prices and no smaller than any of them.
enum ReceiptFinder {
    static let fewestPrices = 3

    struct Line { var text: String; var box: CGRect }
    private struct Price { var value: Double; var box: CGRect }

    static func isReceipt(_ image: CGImage) -> Bool {
        // A quick look rules out nearly every photo; the careful one can read more alphabets.
        let quick = read(image, .fast)
        return prices(in: quick).count > fewestPrices && (isReceipt(quick) || isReceipt(read(image, .accurate)))
    }

    private static func read(_ image: CGImage, _ level: VNRequestTextRecognitionLevel) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = level == .accurate
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { found in found.topCandidates(1).first.map { Line(text: $0.string, box: found.boundingBox) } }
    }

    private static func prices(in lines: [Line]) -> [Price] {
        lines.compactMap { line in
            line.text.firstMatch(of: #/(\d{1,6})\s?[.,]\s?(\d{2})\D{0,4}$/#).flatMap { match in
                Double("\(match.1).\(match.2)").map { Price(value: $0, box: line.box) }
            }
        }
    }

    /// Print on thin paper often turns the T into another straight letter.
    private nonisolated(unsafe) static let total = #/(^|[^\p{L}])([til1]otal[et]?|totaal|sub-?total|sum(me|a)?|somme|gesamt(betrag)?|i alt|at betale|att betala|å betale|celkem|razem|ukupno|общо|обща сума|сума|итого|всичко)([^\p{L}]|$)/#.ignoresCase()

    /// Boxes have their origin at the lower left, as Vision gives them.
    static func isReceipt(_ lines: [Line]) -> Bool {
        let prices = prices(in: lines)
        return lines.contains { line in
            guard line.text.contains(total) else { return false }
            // On paper that lies at an angle, the amount is a little higher or lower than its line.
            let beside = prices.filter { abs($0.box.midY - line.box.midY) < max(line.box.height, $0.box.height) * 2 && $0.box.maxX >= line.box.maxX - 0.01 }
            return beside.contains { amount in
                let above = prices.filter { $0.box.midY > amount.box.midY + amount.box.height / 2 }
                return above.count >= fewestPrices && above.allSatisfy { $0.value <= amount.value }
            }
        }
    }
}
