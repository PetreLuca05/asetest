import UIKit

/// One shot: the frame, when it was taken, and the answers, which fill in while
/// they arrive.
@MainActor
final class Capture: ObservableObject, Identifiable {
    nonisolated let id: UUID
    /// In the order they were taken or picked.
    let images: [UIImage]
    let date: Date
    let origin: PhotoOrigin
    /// From the Test button: not sent, not saved.
    let isSample: Bool
    /// The phone's count of the questions, if it was already started before sending.
    var counting: Task<Int, Never>?
    @Published var items: [AnswerItem] = []
    @Published var isLoading = true
    @Published var error: String?
    /// The app was closed, or ran out of background time, before the answers were finished.
    @Published var isInterrupted = false
    /// The material isn't in Claude's cache, so this check takes longer than iOS allows in the background.
    @Published var isCold = false
    /// Probably takes longer than iOS allows in the background, for other reasons.
    @Published var isLong = false
    /// Answers from an earlier try, shown until the new ones arrive.
    private var hasOldItems = false

    init(id: UUID = UUID(), images: [UIImage], date: Date, origin: PhotoOrigin, isSample: Bool = false) {
        self.id = id
        self.images = images
        self.date = date
        self.origin = origin
        self.isSample = isSample
    }

    func begin() {
        isLoading = true
        isInterrupted = false
        isCold = false
        isLong = images.count > 1
        error = nil
        hasOldItems = !items.isEmpty
    }

    func update(_ item: AnswerItem) {
        if hasOldItems {
            items = []
            hasOldItems = false
        }
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
            items.sort { $0.id < $1.id }
        }
    }

    /// Nothing more will arrive.
    func finish(error: String?, isInterrupted: Bool = false) {
        self.error = error
        self.isInterrupted = isInterrupted
        isLoading = false
        for index in items.indices where items[index].label == .searching {
            items[index].label = .failed
        }
    }
}

/// A day's worth of captures, for the foldered History list.
struct HistoryGroup: Identifiable {
    let id: Date          // start of day
    let label: String     // "Today", "Yesterday", or a date
    let items: [Capture]
}

/// Keeps every picture and its answers on the phone: one folder per capture with
/// photo.jpg, photo-2.jpg and so on, and answers.json.
struct HistoryStore {
    var folder = URL.applicationSupportDirectory.appending(path: "History", directoryHint: .isDirectory)

    private struct Saved: Codable {
        let date: Date
        let items: [AnswerItem]
        let isFinished: Bool
        let error: String?
        // Missing in captures saved before these existed.
        let isInterrupted: Bool?
        let origin: PhotoOrigin?
    }

    /// Called before the picture is sent, so it is kept whatever happens to the check.
    @MainActor func add(_ capture: Capture) throws {
        let place = folder.appending(path: capture.id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        for (index, image) in capture.images.enumerated() {
            guard let jpeg = image.jpegData(compressionQuality: 0.9) else { throw CocoaError(.fileWriteUnknown) }
            try jpeg.write(to: photo(index, in: place), options: .atomic)
        }
        try update(capture)
    }

    private func photo(_ index: Int, in place: URL) -> URL {
        place.appending(path: index == 0 ? "photo.jpg" : "photo-\(index + 1).jpg")
    }

    @MainActor func update(_ capture: Capture) throws {
        let saved = Saved(date: capture.date, items: capture.items,
                          isFinished: !capture.isLoading, error: capture.error,
                          isInterrupted: capture.isInterrupted, origin: capture.origin)
        let file = folder.appending(path: "\(capture.id.uuidString)/answers.json")
        try JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }

    /// Newest first. The pictures are only decoded when they are shown.
    @MainActor func load() -> [Capture] {
        let places = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return places.compactMap { place -> Capture? in
            guard let id = UUID(uuidString: place.lastPathComponent),
                  let data = try? Data(contentsOf: place.appending(path: "answers.json")),
                  let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
            let images = (0..<ServerClient.maxPictures).compactMap { UIImage(contentsOfFile: photo($0, in: place).path) }
            guard !images.isEmpty else { return nil }
            let capture = Capture(id: id, images: images, date: saved.date, origin: saved.origin ?? .camera)
            capture.items = saved.items
            // Still marked as running: the app was closed in the middle of it.
            capture.finish(error: saved.error, isInterrupted: !saved.isFinished || saved.isInterrupted == true)
            return capture
        }
        .sorted { $0.date > $1.date }
    }
}
