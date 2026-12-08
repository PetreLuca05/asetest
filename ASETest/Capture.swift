import UIKit

/// One conversation: pictures and their answers, which fill in while they arrive.
/// Pictures added later are a batch of their own, with their own request.
@MainActor
final class Capture: ObservableObject, Identifiable {

    /// Pictures that were sent together.
    struct Batch: Identifiable {
        let id: Int   // 0, 1, 2 and so on
        /// In the order they were taken or picked.
        let images: [UIImage]
        let origin: PhotoOrigin
        var error: String?
        /// The app was closed, or ran out of background time, before the answers were finished.
        var isInterrupted = false
    }

    nonisolated let id: UUID
    let date: Date
    /// From the Test button: not sent, not saved.
    let isSample: Bool
    @Published private(set) var batches: [Batch]
    /// Of all batches, in order. See `itemID`.
    @Published private(set) var items: [AnswerItem]
    /// The batch whose answers are on their way.
    @Published private(set) var running: Int?
    /// The material isn't in Claude's cache, so this check takes longer than iOS allows in the background.
    @Published var isCold = false
    /// Probably takes longer than iOS allows in the background, for other reasons.
    @Published var isLong = false
    /// Answers from an earlier try, shown until the new ones arrive.
    private var hasOldItems = false

    var images: [UIImage] { batches.flatMap(\.images) }
    var isLoading: Bool { running != nil }
    var isInterrupted: Bool { batches.contains(where: \.isInterrupted) }
    var error: String? { batches.lazy.compactMap(\.error).first }

    init(id: UUID = UUID(), batches: [Batch], items: [AnswerItem] = [], date: Date, isSample: Bool = false) {
        self.id = id
        self.batches = batches
        self.items = items
        self.date = date
        self.isSample = isSample
        failSearches()
    }

    convenience init(images: [UIImage], date: Date, origin: PhotoOrigin, isSample: Bool = false) {
        self.init(batches: [Batch(id: 0, images: images, origin: origin)], date: date, isSample: isSample)
    }

    /// Every request numbers its questions itself, so each batch gets its own range.
    private static let idsPerBatch = 100_000
    static func itemID(_ id: Int, in batch: Int) -> Int { batch * idsPerBatch + id }
    static func batch(of itemID: Int) -> Int { itemID / idsPerBatch }

    func items(in batch: Int) -> [AnswerItem] { items.filter { Self.batch(of: $0.id) == batch } }

    /// Returns the new batch.
    func add(_ images: [UIImage], origin: PhotoOrigin) -> Int {
        batches.append(Batch(id: batches.count, images: images, origin: origin))
        return batches.count - 1
    }

    func begin(_ batch: Int) {
        running = batch
        isCold = false
        isLong = batches[batch].images.count > 1
        batches[batch].error = nil
        batches[batch].isInterrupted = false
        hasOldItems = !items(in: batch).isEmpty
    }

    /// An answer as the server sent it, for the running batch.
    func update(_ item: AnswerItem) {
        guard let running else { return }
        if hasOldItems {
            items.removeAll { Self.batch(of: $0.id) == running }
            hasOldItems = false
        }
        var item = item
        item.id = Self.itemID(item.id, in: running)
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
            items.sort { $0.id < $1.id }
        }
    }

    /// What can be read aloud, in order. The answers arrive out of order, so while they do
    /// this stops at the first gap and only ever grows at the end.
    var readable: [AnswerItem] {
        guard let running else { return items.filter(\.isComplete) }
        let earlier = items.filter { Self.batch(of: $0.id) < running && $0.isComplete }
        let new = items(in: running)
        guard !hasOldItems, let first = new.first?.id else { return earlier }
        // A sheet can start at 16. The server splits the questions in turn over three
        // requests, so nothing comes before three in a row.
        guard first <= Self.itemID(1, in: running) || new.prefix(3).map(\.id) == [first, first + 1, first + 2] else { return earlier }
        return earlier + new.enumerated().prefix { $1.id == first + $0 && $1.isComplete }.map(\.element)
    }

    /// Nothing more will arrive.
    func finish(error: String?, isInterrupted: Bool = false) {
        guard let running else { return }
        batches[running].error = error
        batches[running].isInterrupted = isInterrupted
        self.running = nil
        failSearches()
    }

    func setError(_ error: String, in batch: Int) { batches[batch].error = error }

    private func failSearches() {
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
        struct Batch: Codable {
            let pictures: Int
            let origin: PhotoOrigin
            let isFinished: Bool
            let error: String?
            let isInterrupted: Bool
        }
        let date: Date
        let items: [AnswerItem]
        /// Missing in captures saved before pictures could be added. Those have the rest instead.
        var batches: [Batch]?
        var isFinished: Bool?
        var error: String?
        var isInterrupted: Bool?
        var origin: PhotoOrigin?
    }

    /// Called before pictures are sent, so they are kept whatever happens to the check.
    /// Those that are already there stay as they are.
    @MainActor func add(_ capture: Capture) throws {
        let place = folder.appending(path: capture.id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        for (index, image) in capture.images.enumerated()
        where !FileManager.default.fileExists(atPath: photo(index, in: place).path) {
            guard let jpeg = image.jpegData(compressionQuality: 0.9) else { throw CocoaError(.fileWriteUnknown) }
            try jpeg.write(to: photo(index, in: place), options: .atomic)
        }
        try update(capture)
    }

    private func photo(_ index: Int, in place: URL) -> URL {
        place.appending(path: index == 0 ? "photo.jpg" : "photo-\(index + 1).jpg")
    }

    @MainActor func update(_ capture: Capture) throws {
        let saved = Saved(date: capture.date, items: capture.items, batches: capture.batches.map {
            .init(pictures: $0.images.count, origin: $0.origin, isFinished: capture.running != $0.id,
                  error: $0.error, isInterrupted: $0.isInterrupted)
        })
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
            var images: [UIImage] = []
            while let image = UIImage(contentsOfFile: photo(images.count, in: place).path) { images.append(image) }
            guard !images.isEmpty else { return nil }
            let old = Saved.Batch(pictures: images.count, origin: saved.origin ?? .camera, isFinished: saved.isFinished ?? true,
                                  error: saved.error, isInterrupted: saved.isInterrupted ?? false)
            var batches: [Capture.Batch] = []
            for batch in saved.batches ?? [old] {
                let own = Array(images.prefix(batch.pictures))
                guard !own.isEmpty else { break }
                images.removeFirst(own.count)
                // Still marked as running: the app was closed in the middle of it.
                batches.append(.init(id: batches.count, images: own, origin: batch.origin, error: batch.error,
                                     isInterrupted: !batch.isFinished || batch.isInterrupted))
            }
            guard !batches.isEmpty else { return nil }
            return Capture(id: id, batches: batches, items: saved.items, date: saved.date)
        }
        .sorted { $0.date > $1.date }
    }
}
