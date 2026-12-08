import SwiftUI
import QuickLook

/// What tests are checked against, and the class PDFs to read on the phone.
struct MemoryView: View {
    @ObservedObject var store: MemoryStore
    @State private var isPicking = false
    @State private var preview: URL?
    @State private var chapters: [Chapter] = []
    @State private var serverError: String?
    @AppStorage(CheckSettings.chapterKey) private var chapter = ""
    @AppStorage(CheckSettings.cacheKey) private var cache = "5m"

    private var selected: [Chapter] { chapters.filter { chapter.isEmpty || $0.chapter == chapter } }
    private var files: Int { selected.reduce(0) { $0 + $1.files } }
    private var pages: Int { selected.reduce(0) { $0 + $1.pages } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Chapter", selection: $chapter) {
                        Text("All chapters").tag("")
                        ForEach(chapters) { Text($0.chapter).tag($0.chapter) }
                        // Keeps the choice visible while the list is loading.
                        if !chapter.isEmpty, !chapters.contains(where: { $0.chapter == chapter }) {
                            Text(chapter).tag(chapter)
                        }
                    }
                    Picker("Keep ready for", selection: $cache) {
                        Text("5 minutes").tag("5m")
                        Text("1 hour").tag("1h")
                    }
                } header: {
                    Text("Used for answers")
                } footer: {
                    if let serverError {
                        Text(serverError).foregroundStyle(.red)
                    } else if !chapters.isEmpty {
                        Text("\(files) documents, \(pages) pages on the server. One chapter is cheaper than all of them. 1 hour costs more on the first check, and pays off when checks are more than 5 minutes apart.\n\nA single chapter is loaded early, when you open the camera or gallery: \(EarlyLoads.today) of \(EarlyLoads.dailyLimit) early loads used today. All chapters load only when you send a picture.")
                    }
                }
                Section {
                    ForEach(store.materials) { material in
                        Button { preview = material.url } label: { row(material) }
                            .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        offsets.map { store.materials[$0] }.forEach(store.remove)
                    }
                } header: {
                    Text("PDFs on this phone")
                } footer: {
                    Text("For reading only. A new PDF is used for answers after it has been converted and uploaded from the Mac.")
                }
            }
            .task { await loadChapters() }
            .refreshable { await loadChapters() }
            .navigationTitle("Memory")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if store.isImporting {
                        ProgressView()
                    } else {
                        Button("Add PDFs", systemImage: "plus") { isPicking = true }
                    }
                }
            }
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.pdf],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await store.add(urls) }
            case .failure(let error): store.importError = error.localizedDescription
            }
        }
        .quickLookPreview($preview)
        .alert("Something went wrong", isPresented: Binding(
            get: { store.importError != nil },
            set: { if !$0 { store.importError = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(store.importError ?? "")
        }
    }

    private func loadChapters() async {
        do {
            chapters = try await ServerClient.chapters()
            serverError = nil
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            serverError = error.localizedDescription
        }
    }

    private func row(_ material: Material) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.richtext")
                .font(.title2)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 3) {
                Text(material.name).lineLimit(2)
                Text("\(material.pages) pages · \(size(material.bytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    private func size(_ bytes: Int) -> String {
        Int64(bytes).formatted(.byteCount(style: .file))
    }
}
