import UIKit

/// One shot: the frame, when it was taken, and the answers, which fill in while
/// they arrive.
@MainActor
final class Capture: ObservableObject, Identifiable {
    nonisolated let id: UUID
    let image: UIImage
    let date: Date
    @Published var items: [AnswerItem] = []
    @Published var isLoading = true
    @Published var error: String?

    init(id: UUID = UUID(), image: UIImage, date: Date) {
        self.id = id
        self.image = image
        self.date = date
    }

    func update(_ item: AnswerItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
            items.sort { $0.id < $1.id }
        }
    }

    /// Nothing more will arrive.
    func finish(error: String?) {
        self.error = error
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
    }

    /// Called when the picture is taken, so it is kept even if the check fails.
    @MainActor func add(_ capture: Capture) throws {
        let place = folder.appending(path: capture.id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        guard let jpeg = capture.image.jpegData(compressionQuality: 0.9) else { throw CocoaError(.fileWriteUnknown) }
        try jpeg.write(to: place.appending(path: "photo.jpg"), options: .atomic)
        try update(capture)
    }

    @MainActor func update(_ capture: Capture) throws {
        let saved = Saved(date: capture.date, items: capture.items,
                          isFinished: !capture.isLoading, error: capture.error)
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
            let capture = Capture(id: id, image: image, date: saved.date)
            capture.items = saved.items
            capture.finish(error: saved.isFinished ? saved.error : "The app closed before the answers were finished")
            return capture
        }
        .sorted { $0.date > $1.date }
    }
}
