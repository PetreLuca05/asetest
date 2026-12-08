import UIKit

/// The Test button: a made-up sheet goes through the same steps as a real picture, but the
/// answers are built in. Nothing is sent or charged.
enum SampleCheck {
    private struct Question {
        let text: String
        let options: [String]
        let answer: String
        let label: AnswerItem.Label
    }

    private static let questions = [
        Question(text: "1. Mărfurile neunionale circulă pe teritoriul vamal unional sub acoperirea documentului:",
                 options: ["a. T1", "b. T2", "c. CMR"], answer: "a. T1", label: .material),
        Question(text: "2. Sunt regimuri vamale speciale:",
                 options: ["a. tranzitul vamal unional", "b. exportul", "c. perfecționarea activă", "d. antrepozitarea vamală"],
                 answer: "a. tranzitul vamal unional\nc. perfecționarea activă\nd. antrepozitarea vamală", label: .material),
        Question(text: "3. Durata operațiunilor de logistică include:",
                 options: ["a. doar timpul petrecut la vamă", "b. timpul total necesar pentru tranzitul mărfurilor de la locul de expediție la locul de destinație"],
                 answer: "b. timpul total necesar pentru tranzitul mărfurilor de la locul de expediție la locul de destinație", label: .material),
        Question(text: "4. Capitala Franței este:",
                 options: ["a. Lyon", "b. Paris", "c. Marsilia"], answer: "b. Paris", label: .general),
    ]

    static func picture() -> UIImage {
        let size = CGSize(width: 1240, height: 1500)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            var y: CGFloat = 70
            func write(_ text: String, indent: CGFloat, font: UIFont) {
                let text = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor.black])
                let box = CGSize(width: size.width - 160 - indent, height: 1000)
                let height = text.boundingRect(with: box, options: .usesLineFragmentOrigin, context: nil).height
                text.draw(with: CGRect(x: 80 + indent, y: y, width: box.width, height: height), options: .usesLineFragmentOrigin, context: nil)
                y += height + 14
            }
            write("Test de probă", indent: 0, font: .boldSystemFont(ofSize: 48))
            for question in questions {
                y += 30
                write(question.text, indent: 0, font: .boldSystemFont(ofSize: 34))
                for option in question.options { write(option, indent: 40, font: .systemFont(ofSize: 32)) }
            }
        }
    }

    /// Sends the same updates as the server, with similar waits.
    static func run(_ image: UIImage, onItem: @MainActor (AnswerItem) -> Void) async throws {
        _ = await QuestionCounter.count(image)
        try await Task.sleep(for: .seconds(3))
        for (index, question) in questions.enumerated() {
            func send(_ answer: String, _ label: AnswerItem.Label, _ status: AnswerItem.Source.Status) async {
                await onItem(AnswerItem(
                    id: index + 1, question: question.text, answer: answer, confidence: answer.isEmpty || status == .checking ? nil : 95,
                    label: label, source: .init(status: status, file: label == .material ? "Exemplu" : nil, page: label == .material ? 1 : nil,
                                                quote: label == .material ? "Text de probă, nu din materialul tău" : nil, links: nil)))
            }
            if question.label == .material {
                // Arrives in pieces, like real answers.
                let words = question.answer.split(separator: " ", omittingEmptySubsequences: false)
                for count in stride(from: 2, to: words.count, by: 3) {
                    await send(words[..<count].joined(separator: " "), .material, .checking)
                    try await Task.sleep(for: .milliseconds(120))
                }
                await send(question.answer, .material, .verified)
            } else {
                await send("", .searching, .none)
                try await Task.sleep(for: .seconds(2))
                await send(question.answer, question.label, .none)
            }
            try await Task.sleep(for: .milliseconds(500))
        }
    }
}
