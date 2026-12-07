import UIKit
import Combine

/// Shared state for every mode: owns the stream, the status machine,
/// the capture history, and the full-screen result presentation.
/// Uses the `Capture` / `HistoryGroup` types from Capture.swift.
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
    @Published var history: [Capture] = []
    /// Drives the native .fullScreenCover: set it to show Claude's answer.
    @Published var presentedCapture: Capture?

    let stream = MJPEGStream()

    var errorText: String? {
        if case .error(let e) = status { return e }
        return nil
    }

    /// History grouped by day, newest first, for the foldered list.
    var historyGroups: [HistoryGroup] {
        let cal = Calendar.current
        let byDay = Dictionary(grouping: history) { cal.startOfDay(for: $0.date) }
        return byDay.keys.sorted(by: >).map { day in
            HistoryGroup(id: day,
                         label: Self.dayLabel(day),
                         items: byDay[day]!.sorted { $0.date > $1.date })
        }
    }

    func startStream(_ url: String) { stream.start(urlString: url) }
    func stopStream() { stream.stop() }

    func capture() {
        guard status != .reading else { return }
        guard let frame = stream.image else {
            status = .error("No live frame yet")
            return
        }
        status = .reading
        Task {
            do {
                let text = try await ClaudeClient.analyze(image: frame)
                let shot = Capture(image: frame, date: Date(), answer: text)
                history.insert(shot, at: 0)
                presentedCapture = shot
                status = .response
            } catch {
                status = .error(error.localizedDescription)
            }
        }
    }

    static func dayLabel(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.day().month().year())
    }
}
