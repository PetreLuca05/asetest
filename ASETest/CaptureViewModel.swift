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

    enum AppTab { case pen, phone, chats, controls, memory }
    @Published var tab = AppTab.pen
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
    @Published var presentedCapture: Capture? {
        didSet {
            if oldValue == nil, presentedCapture != nil {
                // From here on, pictures are for the open conversation.
                setAside = (pending, pendingOrigin)
                pending = []
                pictureProblem = nil
            } else if oldValue != nil, presentedCapture == nil {
                (pending, pendingOrigin) = setAside
                setAside = ([], .camera)
                // Closing the answers stops the voice.
                speech.silence()
            }
        }
    }
    /// Pictures that were waiting on Pen or Phone when a conversation was opened.
    private var setAside: (pictures: [Pending], origin: PhotoOrigin) = ([], .camera)
    /// Why pictures couldn't be added or sent, for the conversation.
    @Published private(set) var pictureProblem: String?

    let stream = MJPEGStream()
    let phoneCamera = PhoneCamera()
    private let store = HistoryStore()

    let memory = MemoryStore()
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
    // The tab and the camera inside a conversation can overlap for a moment, so a camera
    // only stops when neither needs it.
    enum CameraUser { case tab, conversation }
    private var penUsers: Set<CameraUser> = []
    private var phoneUsers: Set<CameraUser> = []

    func startPen(for user: CameraUser) {
        clearError()
        let isRunning = !penUsers.isEmpty && stream.isConnected
        penUsers.insert(user)
        if !isRunning { stream.start(urlString: Config.defaultStreamURL) }
    }
    func stopPen(for user: CameraUser) {
        if penUsers.remove(user) != nil, penUsers.isEmpty { stream.stop() }
    }

    func startPhone(for user: CameraUser) {
        clearError()
        phoneUsers.insert(user)
        phoneCamera.start()
    }
    func stopPhone(for user: CameraUser) {
        if phoneUsers.remove(user) != nil, phoneUsers.isEmpty { phoneCamera.stop() }
    }

    func takePen() { take(stream.image) }
    func takePhone() { take(phoneCamera.image) }

    private func take(_ picture: UIImage?) {
        speech.silence()
        guard let picture else {
            status = status == .reading ? status : .error("No picture from the camera yet")
            return
        }
        _ = add([picture], origin: .camera)
    }

    /// Says what is wrong if they can't be added.
    private func add(_ pictures: [UIImage], origin: PhotoOrigin) -> Bool {
        guard pending.isEmpty || pendingOrigin == origin else {
            refuse("Send or remove the \(origin == .camera ? "gallery" : "camera") pictures first")
            return false
        }
        guard pending.count + pictures.count <= ServerClient.maxPictures else {
            refuse("At most \(ServerClient.maxPictures) pictures in one check")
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
                if let index = setAside.pictures.firstIndex(where: { $0.id == new.id }) { setAside.pictures[index].questions = count }
            }
        }
        return true
    }

    private func refuse(_ message: String) {
        if status != .reading { status = .error(message) }
        pictureProblem = message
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
    }

    /// The pictures of one test: they are checked together, as one check. Inside a
    /// conversation their answers are added to it.
    func sendPending() {
        guard status != .reading else { return }
        guard !pending.isEmpty else { return refuse("No pictures to send yet") }
        guard !isCounting else { return }
        isCounting = true
        Task {
            defer { isCounting = false }
            let batch = pending, conversation = presentedCapture
            // One picture hardly ever has too many, so it waits only a moment. Pictures that
            // aren't counted in time count as 0: the server has its own limit.
            let deadline = Date().addingTimeInterval(batch.count == 1 ? 1 : 10)
            while Date() < deadline, pending.contains(where: { $0.questions == nil }) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            let counts = pending.map { $0.questions ?? 0 }
            // Changed, or another check started, while counting.
            guard status != .reading, pending.map(\.id) == batch.map(\.id), presentedCapture?.id == conversation?.id else { return }
            let total = counts.reduce(0, +)
            guard total <= CheckEstimate.maxQuestions else { return refuseLong(counts, total: total) }
            pending = []
            pictureProblem = nil
            check(batch.map(\.image), origin: pendingOrigin, in: conversation, counting: batch.count == 1 ? batch[0].counting : nil)
        }
    }

    /// Nothing is sent, and the pictures stay, so some can be removed for the second check.
    private func refuseLong(_ counts: [Int], total: Int) {
        var sum = 0
        let first = counts.prefix { sum += $0; return sum <= CheckEstimate.maxQuestions }.count
        guard first > 0 else {
            return refuse("About \(total) questions, more than \(CheckEstimate.maxQuestions) for one check. Take the first picture in two parts")
        }
        refuse("About \(total) questions, more than \(CheckEstimate.maxQuestions) for one check. Split them: pictures 1–\(first) first, then the rest")
    }

    /// The pictures of a practice test picked from the gallery: blank questions get answered too.
    /// Camera captures only check answers the student already gave.
    func upload(_ items: [PhotosPickerItem]) async {
        let conversation = presentedCapture?.id
        var photos: [UIImage] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self), let photo = UIImage(data: data) else {
                // Sending the others would leave out questions without anyone noticing.
                return refuse("Could not open photo \(photos.count + 1) of \(items.count). Nothing was sent")
            }
            // History keeps the picture in memory, so don't hold a 48 MP original.
            photos.append(photo.downscaled(maxEdge: ServerClient.maxImageEdge))
        }
        // The conversation they were picked for was closed in the meantime.
        guard presentedCapture?.id == conversation else { return }
        // A single one goes out straight away. Several wait for Send, which shows the cost.
        let isAlone = photos.count == 1 && pending.isEmpty
        guard add(photos, origin: .gallery) else { return }
        if isAlone { sendPending() }
    }

    private func clearError() {
        if errorText != nil { status = .waiting }
        pictureProblem = nil
    }

    private func check(_ pictures: [UIImage], origin: PhotoOrigin, in conversation: Capture?, counting: Task<Int, Never>?) {
        guard status != .reading, !pictures.isEmpty else { return }
        if let conversation {
            let batch = conversation.add(pictures, origin: origin)
            return send(conversation, batch: batch, counting: counting) { try $0.add(conversation) }
        }
        let shot = Capture(images: pictures, date: Date(), origin: origin)
        history.insert(shot, at: 0)
        Task {
            // The gallery is still sliding away, and iOS drops a screen opened on
            // top of that. The request below doesn't wait for this.
            if origin == .gallery { try? await Task.sleep(for: .milliseconds(600)) }
            presentedCapture = shot
        }
        send(shot, batch: 0, counting: counting) { try $0.add(shot) }
    }

    /// The Test button in Controls: the whole flow with a sample sheet, free.
    func runTest() {
        guard status != .reading else { return }
        let shot = Capture(images: [SampleCheck.picture()], date: Date(), origin: .gallery, isSample: true)
        presentedCapture = shot
        send(shot, batch: 0) { _ in }
    }

    /// Only ever called by the Retry button: every try is charged.
    func retry(_ shot: Capture, batch: Int) {
        guard status != .reading else { return }
        send(shot, batch: batch) { if !shot.isSample { try $0.add(shot) } }
    }

    /// Sends the pictures of one batch, and keeps going for as long as iOS allows if the
    /// app leaves the screen.
    private func send(_ shot: Capture, batch: Int, counting: Task<Int, Never>? = nil, save: (HistoryStore) throws -> Void) {
        let images = shot.batches[batch].images, origin = shot.batches[batch].origin
        status = .reading
        shot.begin(batch)
        // The phone must not lock itself in the middle of a check.
        KeepAwake.set("check", true)
        speech.silence()
        speech.load(shot)   // so Play can't read the previous test
        var saveError: String?
        do { try save(store) } catch { saveError = error.localizedDescription }

        let time = BackgroundTime()
        var isOver = false
        var isAnnounced = false
        var request: Task<Void, Never>?

        // Whichever comes first ends the check: the server, an error, or iOS.
        func end(error: String? = nil, isInterrupted: Bool = false) {
            guard !isOver else { return }
            isOver = true
            KeepAwake.set("check", false)
            shot.finish(error: error, isInterrupted: isInterrupted)
            if saveError == nil, !shot.isSample {
                do { try store.update(shot) } catch { saveError = error.localizedDescription }
            }
            if let saveError {
                shot.setError([error, "Not saved in Chats: \(saveError)"].compactMap { $0 }.joined(separator: "\n"), in: batch)
            }
            if isInterrupted {
                status = .error("The check was interrupted")
            } else {
                status = error.map { .error($0) } ?? .response
            }
            if speech.captureID == shot.id { speech.load(shot) }
            // Nothing tells the user outside the app: no sound and no notification.
            if error == nil, !isAnnounced, canRead(shot), !speech.isPlaying, let first = speech.firstIndex(inBatch: batch) {
                speech.start(at: first)
            }
            time.end()
        }

        time.begin {
            end(isInterrupted: true)
            request?.cancel()
        }
        let settings = CheckSettings.current
        func show(_ item: AnswerItem) {
            guard !isOver else { return }
            shot.update(item)
            if item.isComplete, speech.captureID == shot.id {
                speech.load(shot)
                // Starts with the first answer. The others are read as they arrive.
                if !isAnnounced, let first = speech.firstIndex(inBatch: batch), canRead(shot) {
                    isAnnounced = true
                    // Earlier answers are still being read: it gets to the new ones by itself.
                    if !speech.isPlaying { speech.start(at: first) }
                }
            }
            // Keeps what is ready even if the app gets closed. end() reports errors.
            if item.isComplete, !shot.isSample { try? store.update(shot) }
        }
        request = Task {
            if shot.isSample {
                // Only fails when it is cancelled, and then it is over already.
                try? await SampleCheck.run(images[0], onItem: show)
                return end()
            }
            // Counted next to the check, not before it. Several pictures are always long.
            if images.count == 1 {
                Task {
                    let counting = counting ?? Task { await QuestionCounter.count(images[0]) }
                    let questions = await counting.value
                    if !isOver { shot.isLong = CheckEstimate.isLong(pictures: 1, questions: questions) }
                }
            }
            shot.isCold = await CacheWarmer.shared.isCold(settings)
            do {
                try await ServerClient.check(images, origin: origin, settings: settings, onItem: show)
                end()
            } catch {
                end(error: error.localizedDescription)
            }
        }
    }

    /// Only answers that are on screen are read by themselves.
    private func canRead(_ shot: Capture) -> Bool {
        presentedCapture?.id == shot.id && speech.captureID == shot.id
            && UIApplication.shared.applicationState != .background
            && speech.isOn
    }

    /// Gets the selected chapter into Claude's cache while a photo is being picked or
    /// taken. Does nothing for a whole class or after the daily limit, and is never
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
