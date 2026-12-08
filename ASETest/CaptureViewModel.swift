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
    /// Pictures that go out together with the next Send. All from the camera or all
    /// from the gallery, because the server treats those differently.
    @Published private(set) var pending: [Pending] = []
    private var pendingOrigin = PhotoOrigin.camera

    struct Pending: Identifiable {
        let id = UUID()
        let image: UIImage
        var questions: Int?   // nil while the phone is still counting
        let counting: Task<Int, Never>
    }
    /// Drives the native .fullScreenCover: set it to show Claude's answer.
    @Published var presentedCapture: Capture?

    let stream = MJPEGStream()
    let phoneCamera = PhoneCamera()
    let memory = MemoryStore()
    private let store = HistoryStore()

    private let speech = SpeechPlayer.shared
    private var isCounting = false

    init() {
        history = store.load()
        // Ready for the Controls tab and the Action button, but silent.
        if let last = history.first { speech.load(last) }
    }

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

    func takePen() { take(stream.image) }
    func takePhone() { take(phoneCamera.image) }

    private func take(_ picture: UIImage?) {
        speech.silence()
        guard let picture else {
            status = status == .reading ? status : .error("No picture from the camera yet")
            return speech.say("Nu am imagine de la cameră")
        }
        guard add([picture], origin: .camera) else { return }
        speech.say("Poza \(pending.count)")
    }

    /// Says what is wrong if they can't be added.
    private func add(_ pictures: [UIImage], origin: PhotoOrigin) -> Bool {
        guard pending.isEmpty || pendingOrigin == origin else {
            refuse("Send or remove the \(origin == .camera ? "gallery" : "camera") pictures first",
                   saying: "Trimite sau șterge întâi pozele \(origin == .camera ? "din galerie" : "de la cameră")")
            return false
        }
        guard pending.count + pictures.count <= ServerClient.maxPictures else {
            refuse("At most \(ServerClient.maxPictures) pictures in one check", saying: "Cel mult \(ServerClient.maxPictures) poze. Ai deja \(pending.count)")
            return false
        }
        clearError()
        pendingOrigin = origin
        for picture in pictures {
            let new = Pending(image: picture, counting: Task { await QuestionCounter.count(picture) })
            pending.append(new)
            Task {
                let count = await new.counting.value
                if let index = pending.firstIndex(where: { $0.id == new.id }) { pending[index].questions = count }
            }
        }
        return true
    }

    private func refuse(_ message: String, saying spoken: String) {
        if status != .reading { status = .error(message) }
        speech.say(spoken)
    }

    /// For the Send button. nil for a single picture.
    var pendingCost: String? {
        guard pending.count > 1 else { return nil }
        let settings = CheckSettings.current
        let counts = pending.compactMap(\.questions)
        return CheckEstimate.text(CheckEstimate.cost(
            pictures: pending.map(\.image), questions: counts.count == pending.count ? max(counts.reduce(0, +), 1) : nil,
            material: settings.materialTokens, isCold: !CacheWarmer.isWarm(settings), cache: settings.cache))
    }

    func removePending(at index: Int) {
        guard pending.indices.contains(index) else { return }
        pending.remove(at: index)
        clearError()
        speech.say(pending.isEmpty ? "Poză ștearsă. Nu mai sunt poze" : "Poză ștearsă. Au rămas \(pending.count)")
    }

    /// The pictures of one test: they are checked together, as one check.
    func sendPending() {
        guard status != .reading else { return speech.say("Încă citesc testul anterior") }
        guard !pending.isEmpty else { return speech.say("Nicio poză de trimis") }
        guard !isCounting else { return }
        isCounting = true
        Task {
            defer { isCounting = false }
            let batch = pending
            if batch.count > 1, batch.contains(where: { $0.questions == nil }) { speech.say("Număr întrebările") }
            // One picture hardly ever has too many, so it waits only a moment. Pictures that
            // aren't counted in time count as 0: the server has its own limit.
            let deadline = Date().addingTimeInterval(batch.count == 1 ? 1 : 10)
            while Date() < deadline, pending.contains(where: { $0.questions == nil }) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            let counts = pending.map { $0.questions ?? 0 }
            // Changed, or another check started, while counting.
            guard status != .reading, pending.map(\.id) == batch.map(\.id) else { return }
            let total = counts.reduce(0, +)
            guard total <= CheckEstimate.maxQuestions else { return refuseLong(counts, total: total) }
            pending = []
            check(batch.map(\.image), origin: pendingOrigin, counting: batch.count == 1 ? batch[0].counting : nil)
        }
    }

    /// Nothing is sent, and the pictures stay, so some can be removed for the second check.
    private func refuseLong(_ counts: [Int], total: Int) {
        var sum = 0
        let first = counts.prefix { sum += $0; return sum <= CheckEstimate.maxQuestions }.count
        guard first > 0 else {
            return refuse("About \(total) questions, more than \(CheckEstimate.maxQuestions) for one check. Take the first picture in two parts",
                          saying: "Sunt cam \(total) de întrebări, prea multe. Fă prima poză din două bucăți. Nu am trimis nimic")
        }
        refuse("About \(total) questions, more than \(CheckEstimate.maxQuestions) for one check. Split them: pictures 1–\(first) first, then the rest",
               saying: "Sunt cam \(total) de întrebări, prea multe. Împarte în două verificări: întâi primele \(first) poze, apoi restul. Nu am trimis nimic")
    }

    /// The pictures of a practice test picked from the gallery: blank questions get answered too.
    /// Camera captures only check answers the student already gave.
    func upload(_ items: [PhotosPickerItem]) async {
        var photos: [UIImage] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self), let photo = UIImage(data: data) else {
                // Sending the others would leave out questions without anyone noticing.
                if status != .reading { status = .error("Could not open photo \(photos.count + 1) of \(items.count). Nothing was sent") }
                return speech.say("Nu am putut deschide o poză. Nu am trimis nimic")
            }
            // History keeps the picture in memory, so don't hold a 48 MP original.
            photos.append(photo.downscaled(maxEdge: ServerClient.maxImageEdge))
        }
        // A single one goes out straight away. Several wait for Send, which shows the cost.
        let isAlone = photos.count == 1 && pending.isEmpty
        guard add(photos, origin: .gallery) else { return }
        if isAlone { sendPending() } else { speech.say("\(pending.count) poze pregătite. Apasă trimite") }
    }

    private func clearError() {
        if errorText != nil { status = .waiting }
    }

    private func check(_ pictures: [UIImage], origin: PhotoOrigin, counting: Task<Int, Never>? = nil) {
        guard status != .reading, !pictures.isEmpty else { return }
        let shot = Capture(images: pictures, date: Date(), origin: origin)
        shot.counting = counting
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
        KeepAwake.set("check", true)
        speech.silence()
        speech.load(shot)   // so Play can't read the previous test
        speech.say(shot.images.count == 1 ? "Trimit poza" : "Trimit \(shot.images.count) poze")
        var saveError: String?
        do { try save(store) } catch { saveError = error.localizedDescription }

        let time = BackgroundTime()
        var isOver = false
        var request: Task<Void, Never>?

        // Whichever comes first ends the check: the server, an error, or iOS.
        func end(error: String? = nil, isInterrupted: Bool = false) {
            guard !isOver else { return }
            isOver = true
            KeepAwake.set("check", false)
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
            speech.load(shot)
            guard UIApplication.shared.applicationState == .background else {
                announce(failed: error != nil)
                return time.end()
            }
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
            // Counted next to the check, not before it. Several pictures are always long.
            if shot.images.count == 1 {
                Task {
                    let counting = shot.counting ?? Task { await QuestionCounter.count(shot.images[0]) }
                    let questions = await counting.value
                    shot.isLong = CheckEstimate.isLong(pictures: 1, questions: questions)
                }
            }
            shot.isCold = await CacheWarmer.shared.isCold(settings)
            do {
                try await ServerClient.check(shot.images, origin: shot.origin, settings: settings) { item in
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

    private func announce(failed: Bool) {
        let count = speech.paragraphs.count
        let answers = count == 1 ? "un răspuns" : "\(count) răspunsuri"
        if failed {
            speech.say(count == 0 ? "Verificarea a eșuat" : "Verificarea s-a oprit. Am doar \(answers)")
        } else if UserDefaults.standard.object(forKey: SpeechPlayer.autoplayKey) as? Bool ?? true {
            speech.start(announcing: "Gata, \(answers)")
        } else {
            speech.say("Gata, \(answers)")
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
