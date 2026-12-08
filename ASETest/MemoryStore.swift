import Foundation
import PDFKit
import Vision

/// A class PDF the student uploaded.
struct Material: Identifiable, Sendable {
    let url: URL
    let pages: Int
    let bytes: Int
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// The PDFs kept on the phone. With "This iPhone" chosen, answers come from them.
@MainActor
final class MemoryStore: ObservableObject {

    nonisolated static let maxBytes = 22_000_000
    nonisolated static let maxPages = 600

    @Published private(set) var materials: [Material] = []
    @Published private(set) var isImporting = false
    @Published private(set) var isReading = false
    @Published var importError: String?

    private let folder = LocalMaterial.folder

    var totalBytes: Int { materials.reduce(0) { $0 + $1.bytes } }
    var totalPages: Int { materials.reduce(0) { $0 + $1.pages } }

    init() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        materials = files.compactMap { try? Self.inspect($0) }
        sort()
        saveFiles()
    }

    func add(_ urls: [URL]) async {
        isImporting = true
        defer { isImporting = false }
        var problems: [String] = []
        for url in urls {
            do {
                let (folder, bytes, pages) = (folder, totalBytes, totalPages)
                let material = try await Task.detached {
                    try Self.copy(url, into: folder, usedBytes: bytes, usedPages: pages)
                }.value
                materials.append(material)
            } catch {
                problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        sort()
        await prepare()
        if !problems.isEmpty { importError = problems.joined(separator: "\n") }
    }

    /// Removes the app's copy; the original file is untouched.
    func remove(_ material: Material) {
        do {
            try FileManager.default.removeItem(at: material.url)
            materials.removeAll { $0.id == material.id }
            LocalMaterial.forget(material.url)
            saveFiles()
            Task { await prepare() }
        } catch {
            importError = error.localizedDescription
        }
    }

    /// Reads the text of new PDFs, so a check doesn't have to wait for it.
    func prepare() async {
        saveFiles()
        isReading = true
        defer { isReading = false }
        _ = try? await LocalMaterial.encoded()
    }

    private func saveFiles() {
        UserDefaults.standard.set(materials.map { "\($0.url.lastPathComponent):\($0.bytes)" }.joined(separator: "|"), forKey: LocalMaterial.filesKey)
    }

    private func sort() {
        materials.sort { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }

    private enum ImportError: LocalizedError {
        case unreadable, protected, full
        var errorDescription: String? {
            switch self {
            case .unreadable: return "This isn't a readable PDF."
            case .protected:  return "Password-protected PDFs aren't supported."
            case .full:       return "Memory holds up to \(maxBytes / 1_000_000) MB and \(maxPages) pages in total. Remove something first."
            }
        }
    }

    nonisolated private static func inspect(_ url: URL) throws -> Material {
        guard let pdf = PDFDocument(url: url) else { throw ImportError.unreadable }
        guard !pdf.isEncrypted else { throw ImportError.protected }
        guard pdf.pageCount > 0 else { throw ImportError.unreadable }
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return Material(url: url, pages: pdf.pageCount, bytes: bytes)
    }

    nonisolated private static func copy(_ source: URL, into folder: URL,
                                         usedBytes: Int, usedPages: Int) throws -> Material {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let found = try inspect(source)
        guard usedBytes + found.bytes <= maxBytes, usedPages + found.pages <= maxPages else {
            throw ImportError.full
        }
        // Same name already there? "Biology.pdf" -> "Biology 2.pdf"
        var target = folder.appending(path: "\(found.name).pdf")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appending(path: "\(found.name) \(n).pdf")
            n += 1
        }
        try FileManager.default.copyItem(at: source, to: target)
        return Material(url: target, pages: found.pages, bytes: found.bytes)
    }
}

/// The text of the PDFs on this phone, as the server takes it.
enum LocalMaterial {
    /// Which files there are, and how long their text is.
    static let filesKey = "local files"
    static let charactersKey = "local characters"
    static let folder = URL.applicationSupportDirectory.appending(path: "Memory", directoryHint: .isDirectory)
    /// Can be made again at any time.
    private static let texts = URL.cachesDirectory.appending(path: "MemoryText", directoryHint: .isDirectory)

    private struct Document: Codable { let file: String; let pages: [String] }

    private struct Problem: LocalizedError { let errorDescription: String? }

    /// Always the same for the same files, or Claude would load them again.
    static func encoded() async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "pdf" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let documents = files.map { Document(file: $0.lastPathComponent, pages: pages(of: $0)) }
                .filter { $0.pages.contains { !$0.isEmpty } }
            UserDefaults.standard.set(documents.reduce(0) { $0 + $1.pages.reduce(0) { $0 + $1.utf16.count } }, forKey: charactersKey)
            guard !documents.isEmpty else {
                throw Problem(errorDescription: "There is no readable PDF on this iPhone. Add one in Memory, or choose Cloud there")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(documents)
        }.value
    }

    static func forget(_ pdf: URL) { try? FileManager.default.removeItem(at: saved(pdf)) }

    private static func saved(_ pdf: URL) -> URL { texts.appending(path: pdf.lastPathComponent + ".json") }

    private static func pages(of url: URL) -> [String] {
        if let data = try? Data(contentsOf: saved(url)), let pages = try? JSONDecoder().decode([String].self, from: data) { return pages }
        guard let pdf = PDFDocument(url: url) else { return [] }
        let pages = (0..<pdf.pageCount).map { number in
            autoreleasepool { pdf.page(at: number).map(text) ?? "" }
        }
        try? FileManager.default.createDirectory(at: texts, withIntermediateDirectories: true)
        try? JSONEncoder().encode(pages).write(to: saved(url), options: .atomic)
        return pages
    }

    /// Pages that are only a picture are read with text recognition.
    private static func text(_ page: PDFPage) -> String {
        let own = (page.string ?? "").replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard own.count < 50 else { return own }
        let box = page.bounds(for: .cropBox), scale = 2000 / max(box.width, box.height, 1)
        guard let picture = page.thumbnail(of: CGSize(width: box.width * scale, height: box.height * scale), for: .cropBox).cgImage else { return own }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ro-RO", "en-US"]
        try? VNImageRequestHandler(cgImage: picture).perform([request])
        let seen = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        return seen.count > own.count ? seen : own
    }
}
