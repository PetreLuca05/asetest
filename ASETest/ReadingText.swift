import SwiftUI

/// How far the voice is, separate from SpeechPlayer so that only the text being read
/// is redrawn with every word.
@MainActor
final class ReadingProgress: ObservableObject {
    enum Field { case question, answer }

    /// The question being read, or nil.
    @Published private(set) var itemID: Int?
    /// 0 to 1 of the text on screen.
    @Published private(set) var question = 0.0
    @Published private(set) var answer = 0.0

    func start(_ itemID: Int?) {
        self.itemID = itemID
        question = 0
        answer = 0
    }

    /// Moves to the end of a word in about the time it takes to say it.
    func move(_ field: Field, to end: Double, over seconds: Double) {
        withAnimation(.linear(duration: seconds)) {
            switch field {
            case .question: question = end
            case .answer:
                question = 1
                answer = end
            }
        }
    }
}

/// Text that fills with colour while it is read: a progress bar in the shape of the letters.
struct ReadingText: View {
    let text: String
    /// nil = not being read, so plain text.
    let progress: Double?

    var body: some View {
        Text(text)
            .overlay(alignment: .topLeading) {
                if let progress {
                    Group {
                        if #available(iOS 18.0, *) {
                            Text(text).foregroundStyle(.tint).textRenderer(FillRenderer(progress: progress))
                        } else {
                            Text(coloured(progress))
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
    }

    /// Before iOS 18: whole letters, without the smooth edge.
    private func coloured(_ progress: Double) -> AttributedString {
        let end = text.index(text.startIndex, offsetBy: Int(Double(text.count) * min(max(progress, 0), 1)))
        var read = AttributedString(text[..<end]), rest = AttributedString(text[end...])
        read.foregroundColor = .accentColor
        rest.foregroundColor = .clear
        return read + rest
    }
}

@available(iOS 18.0, *)
/// Draws only the part that was read, line by line, cutting through a letter if needed.
private struct FillRenderer: TextRenderer {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let total = layout.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }
        var left = progress * Double(total)   // in letters
        for line in layout {
            guard left > 0 else { return }
            var edge: CGFloat?
            for run in line {
                for letter in run where left > 0 {
                    let box = letter.typographicBounds.rect
                    edge = max(edge ?? box.minX, box.minX + box.width * min(left, 1))
                    left -= 1
                }
            }
            guard let edge else { continue }
            let box = line.typographicBounds.rect
            var filled = context
            // Some letters reach a little outside their line.
            filled.clip(to: Path(CGRect(x: box.minX - 4, y: box.minY - 4, width: edge - box.minX + 4, height: box.height + 8)))
            filled.draw(line)
        }
    }
}
