import UIKit
import Vision

/// Roughly what a check will cost and how long it takes, worked out on the phone.
/// Based on measured checks with three requests each (December 2026).
struct CheckEstimate {
    /// More than this could be cut off halfway, so it has to be two checks.
    static let maxQuestions = 50

    /// A 15-question sheet took 17 to 20 s with the material loaded.
    static func isLong(pictures: Int, questions: Int) -> Bool { pictures > 1 || questions + 6 >= 20 }

    /// In dollars. `questions` nil = not counted yet.
    static func cost(pictures: [UIImage], questions: Int?, material: Int, isCold: Bool, cache: String) -> ClosedRange<Double> {
        let million = 1_000_000.0, requests = 3.0
        let (input, output, read, write) = (2 / million, 10 / million, 0.1 / million, (cache == "1h" ? 4 : 2.5) / million)
        let seen = Double(pictures.reduce(0) { $0 + tokens($1, among: pictures.count) }) * input
        var fixed = requests * (Double(material) * read + seen)
        if isCold { fixed += Double(material) * (write - read) }
        let low = Double(questions ?? pictures.count), high = Double(questions ?? min(maxQuestions, pictures.count * 15))
        // Easy questions need about 120 tokens, hard ones 410. The upper end also has one
        // question in ten outside the material, which sends the pictures once more.
        return (fixed + low * 120 * output)...(fixed + high * 410 * output + high / 10 * (0.03 + seen))
    }

    /// Claude counts a picture in squares of 28 pixels.
    private static func tokens(_ image: UIImage, among count: Int) -> Int {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let scale = min(1, ServerClient.edge(for: count) / max(pixels.width, pixels.height))
        return min(4784, Int((pixels.width * scale / 28).rounded(.up) * (pixels.height * scale / 28).rounded(.up)))
    }

    static func text(_ cost: ClosedRange<Double>) -> String {
        func dollars(_ value: Double) -> String { String(format: "%.2f", (value * 20).rounded() / 20) }
        return "≈ $\(dollars(cost.lowerBound))–\(dollars(max(cost.upperBound, cost.lowerBound + 0.05)))"
    }
}

/// Counts the questions in a picture on the phone, without sending it anywhere.
enum QuestionCounter {
    static func count(_ image: UIImage) async -> Int {
        guard let picture = image.cgImage else { return 0 }
        return await Task.detached(priority: .userInitiated) { count(picture) }.value
    }

    static func count(_ picture: CGImage) -> Int {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["ro-RO", "en-US"]
        try? VNImageRequestHandler(cgImage: picture).perform([request])
        return count(lines: (request.results ?? []).compactMap { $0.topCandidates(1).first?.string })
    }

    /// Printed numbers ("12.", "12)", "12 întrebare", "Întrebarea 12") or first options
    /// ("a."). The numbers are more reliable, because "d." is sometimes read as "a.", but
    /// not every sheet has them.
    static func count(lines: [String]) -> Int {
        let numbers = Set(lines.compactMap { line in
            (line.firstMatch(of: /^\W{0,2}(\d{1,3})\s*(?:[.)](?!\d)|[iîÎI]ntreb)/)
                ?? line.firstMatch(of: /^\W{0,2}[iîÎI]ntrebarea\s+(\d{1,3})/)).flatMap { Int($0.1) }
        })
        let firstOptions = lines.filter { $0.contains(/^\W{0,3}[oO©]?\s?[aA][.)](?:\s|$)/) }.count
        return numbers.count * 3 >= firstOptions * 2 ? numbers.count : firstOptions
    }
}
