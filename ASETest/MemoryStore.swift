import Foundation
import PDFKit

/// A class PDF the student uploaded.
struct Material: Identifiable, Sendable {
    let url: URL
    let pages: Int
    let bytes: Int
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// The class PDFs kept on the phone for reading. Answers use the server's copy.
@MainActor
final class MemoryStore: ObservableObject {

    nonisolated static let maxBytes = 22_000_000
    nonisolated static let maxPages = 600

    @Published private(set) var materials: [Material] = []
    @Published private(set) var isImporting = false
    @Published var importError: String?

    private let folder = URL.applicationSupportDirectory.appending(path: "Memory", directoryHint: .isDirectory)

    var totalBytes: Int { materials.reduce(0) { $0 + $1.bytes } }
    var totalPages: Int { materials.reduce(0) { $0 + $1.pages } }

    init() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        materials = files.compactMap { try? Self.inspect($0) }
        sort()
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
        if !problems.isEmpty { importError = problems.joined(separator: "\n") }
    }

    /// Removes the app's copy; the original file is untouched.
    func remove(_ material: Material) {
        do {
            try FileManager.default.removeItem(at: material.url)
            materials.removeAll { $0.id == material.id }
        } catch {
            importError = error.localizedDescription
        }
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
