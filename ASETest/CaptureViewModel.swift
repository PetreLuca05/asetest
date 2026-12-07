import UIKit
import Combine

/// Shared state for both modes: owns the stream, the status machine,
/// and the Claude call.
@MainActor
final class CaptureViewModel: ObservableObject {

    enum Status: Equatable {
        case waiting     // waiting for a picture
        case reading     // reading a picture (uploading to Claude)
        case response    // OCR response ready
        case error(String)

        var label: String {
            switch self {
            case .waiting:       return "Waiting for picture"
            case .reading:       return "Reading picture…"
            case .response:      return "Response ready"
            case .error(let e):  return "Error: \(e)"
            }
        }
    }

    @Published var status: Status = .waiting
    @Published var answer: String = ""
    @Published var lastShot: UIImage?

    let stream = MJPEGStream()

    func startStream(_ url: String) { stream.start(urlString: url) }
    func stopStream() { stream.stop() }

    func capture() {
        guard status != .reading else { return }
        guard let frame = stream.image else {
            status = .error("No live frame yet")
            return
        }
        lastShot = frame
        answer = ""
        status = .reading
        Task {
            do {
                let text = try await ClaudeClient.analyze(image: frame)
                self.answer = text
                self.status = .response
            } catch {
                self.status = .error(error.localizedDescription)
            }
        }
    }
}
