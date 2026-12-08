import UIKit

/// One shot: the frame, when it was taken, and the answers, which fill in while
/// they arrive.
@MainActor
final class Capture: ObservableObject, Identifiable {
    nonisolated let id: UUID
    let image: UIImage
    let date: Date
    let origin: PhotoOrigin
    @Published var items: [AnswerItem] = []
    @Published var isLoading = true
    @Published var error: String?
    /// The app was closed, or ran out of background time, before the answers were finished.
    @Published var isInterrupted = false
    /// The material isn't in Claude's cache, so this check takes longer than iOS allows in the background.
    @Published var isCold = false
    /// Answers from an earlier try, shown until the new ones arrive.
    private var hasOldItems = false

    init(id: UUID = UUID(), image: UIImage, date: Date, origin: PhotoOrigin) {
        self.id = id
        self.image = image
        self.date = date
        self.origin = origin
    }

    func begin() {
        isLoading = true
        isInterrupted = false
        isCold = false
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
/// photo.jpg and answers.json.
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
        guard let jpeg = capture.image.jpegData(compressionQuality: 0.9) else { throw CocoaError(.fileWriteUnknown) }
        try jpeg.write(to: place.appending(path: "photo.jpg"), options: .atomic)
        try update(capture)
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
                  let image = UIImage(contentsOfFile: place.appending(path: "photo.jpg").path),
                  let data = try? Data(contentsOf: place.appending(path: "answers.json")),
                  let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
            let capture = Capture(id: id, image: image, date: saved.date, origin: saved.origin ?? .camera)
            capture.items = saved.items
            // Still marked as running: the app was closed in the middle of it.
            capture.finish(error: saved.error, isInterrupted: !saved.isFinished || saved.isInterrupted == true)
            return capture
        }
        .sorted { $0.date > $1.date }
    }
}
