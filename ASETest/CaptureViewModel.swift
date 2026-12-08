import UIKit
import Combine
import PhotosUI
import SwiftUI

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
    let phoneCamera = PhoneCamera()
    let memory = MemoryStore()
    private let store = HistoryStore()

    init() { history = store.load() }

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

    // Each camera runs only while its tab is on screen and the app is in the foreground.
    func startPen() {
        clearError()
        stream.start(urlString: Config.defaultStreamURL)
    }
    func stopPen() { stream.stop() }

    func startPhone() {
        clearError()
        phoneCamera.start()
    }
    func stopPhone() { phoneCamera.stop() }

    func capturePen() { check(stream.image, origin: .camera) }
    func capturePhone() { check(phoneCamera.image, origin: .camera) }

    /// A practice test picked from the gallery: blank questions get answered too.
    /// Camera captures only check answers the student already gave.
    func upload(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let photo = UIImage(data: data) else {
            if status != .reading { status = .error("Could not open that photo") }
            return
        }
        // History keeps the picture in memory, so don't hold a 48 MP original.
        check(photo.downscaled(maxEdge: ServerClient.maxImageEdge), origin: .gallery)
    }

    private func clearError() {
        if errorText != nil { status = .waiting }
    }

    private func check(_ picture: UIImage?, origin: PhotoOrigin) {
        guard status != .reading else { return }
        guard let frame = picture else {
            status = .error("No picture from the camera yet")
            return
        }
        let shot = Capture(image: frame, date: Date(), origin: origin)
        history.insert(shot, at: 0)
        Task {
            // The gallery is still sliding away, and iOS drops a screen opened on
            // top of that. The request below doesn't wait for this.
            if origin == .gallery { try? await Task.sleep(for: .milliseconds(600)) }
            presentedCapture = shot
        }
        send(shot) { try $0.add(shot) }
    }

    /// Only ever called by the Retry button: every try is charged.
    func retry(_ shot: Capture) {
        guard status != .reading else { return }
        send(shot) { try $0.update(shot) }
    }

    /// Opens a capture whose notification was tapped.
    func open(_ id: UUID) {
        if let shot = history.first(where: { $0.id == id }) { presentedCapture = shot }
    }

    /// Sends the picture, and keeps going for as long as iOS allows if the app
    /// leaves the screen.
    private func send(_ shot: Capture, save: (HistoryStore) throws -> Void) {
        status = .reading
        shot.begin()
        // The phone must not lock itself in the middle of a check.
        UIApplication.shared.isIdleTimerDisabled = true
        var saveError: String?
        do { try save(store) } catch { saveError = error.localizedDescription }

        let time = BackgroundTime()
        var isOver = false
        var request: Task<Void, Never>?

        // Whichever comes first ends the check: the server, an error, or iOS.
        func end(error: String? = nil, isInterrupted: Bool = false) {
            guard !isOver else { return }
            isOver = true
            UIApplication.shared.isIdleTimerDisabled = false
            shot.finish(error: error, isInterrupted: isInterrupted)
            if saveError == nil {
                do { try store.update(shot) } catch { saveError = error.localizedDescription }
            }
            if let saveError {
                shot.error = [error, "Not saved in History: \(saveError)"].compactMap { $0 }.joined(separator: "\n")
            }
            if isInterrupted {
                status = .error("The check was interrupted")
            } else {
                status = error.map { .error($0) } ?? .response
            }
            guard UIApplication.shared.applicationState == .background else { return time.end() }
            let text = error == nil && !isInterrupted ? "Check finished" : "Check failed"
            Notifier.shared.post(text, for: shot.id) { time.end() }
            // In case iOS never confirms the notification.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { time.end() }
        }

        time.begin {
            end(isInterrupted: true)
            request?.cancel()
        }
        Notifier.shared.askPermission()
        let settings = CheckSettings.current
        request = Task {
            shot.isCold = await CacheWarmer.shared.isCold(settings)
            do {
                try await ServerClient.check(shot.image, origin: shot.origin, settings: settings) { item in
                    guard !isOver else { return }
                    shot.update(item)
                    // Keeps what is ready even if the app gets closed. end() reports errors.
                    if item.isComplete { try? self.store.update(shot) }
                }
                end()
            } catch {
                end(error: error.localizedDescription)
            }
        }
    }

    /// Gets the selected chapter into Claude's cache while a photo is being picked or
    /// taken. Does nothing for "All chapters" or after the daily limit, and is never
    /// called just because the app opened: it costs money.
    func prepareMaterial() {
        guard status != .reading else { return }
        Task { await CacheWarmer.shared.warm(.current) }
    }

    static func dayLabel(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.day().month().year())
    }
}
