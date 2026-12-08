import SwiftUI
import QuickLook

/// What tests are checked against: a class on the server, or the PDFs on this phone.
struct MemoryView: View {
    @ObservedObject var store: MemoryStore
    /// Opened over a camera in a chat, where there are no tabs to leave with.
    var isSheet = false
    @Environment(\.dismiss) private var dismiss
    @State private var isPicking = false
    @State private var preview: URL?
    @AppStorage(CheckSettings.localKey) private var isLocal = false
    @AppStorage(LocalMaterial.charactersKey) private var localCharacters = 0
    @State private var chapters: [Chapter] = Self.saved
    @State private var serverError: String?
    @AppStorage(CheckSettings.courseKey) private var course = CheckSettings.firstCourse
    @AppStorage(CheckSettings.chapterKey) private var chapter = ""
    @AppStorage(CheckSettings.cacheKey) private var cache = "5m"
    @AppStorage(CheckSettings.charactersKey) private var characters = 770_000

    /// Newest first.
    private var years: [Int] { Set(chapters.map(\.year)).sorted(by: >) }
    private func semesters(in year: Int) -> [Int] {
        Set(chapters.filter { $0.year == year }.map(\.semester)).sorted(by: >)
    }
    private var parts: [Chapter] { chapters.filter { $0.course == course } }
    private var selected: [Chapter] { parts.filter { chapter.isEmpty ? !$0.optional : $0.chapter == chapter } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Source", selection: $isLocal) {
                        Label("Cloud", systemImage: "cloud").tag(false)
                        Label("This iPhone", systemImage: "iphone").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                }
                if isLocal { local } else { cloud }
            }
            .listStyle(.plain)   // the only style with headers that stay at the top
            .task { await load() }
            .refreshable { await load() }
            .onChange(of: course + "|" + chapter) { saveSize() }
            .navigationTitle("Memory")
            .toolbar {
                if isSheet {
                    ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                }
                if isLocal {
                    ToolbarItem(placement: .topBarTrailing) {
                        if store.isImporting {
                            ProgressView()
                        } else {
                            Button("Add PDFs", systemImage: "plus") { isPicking = true }
                        }
                    }
                }
            }
            .task(id: isLocal) { if isLocal { await store.prepare() } }
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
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

    @ViewBuilder private var cloud: some View {
        Section {
            LabeledContent("Class", value: course)
            Picker("Part", selection: $chapter) {
                Text("Whole class").tag("")
                ForEach(parts.filter { !$0.optional }) { Text($0.chapter).tag($0.chapter) }
                if parts.contains(where: \.optional) {
                    Section("Long reading") {
                        ForEach(parts.filter(\.optional)) { Text($0.chapter).tag($0.chapter) }
                    }
                }
                // Keeps the choice visible while the list is loading.
                if !chapter.isEmpty, !parts.contains(where: { $0.chapter == chapter }) {
                    Text(chapter).tag(chapter)
                }
            }
            keepReady
        } header: {
            Text("Used for answers")
        } footer: {
            Group {
                if let serverError {
                    Text(serverError).foregroundStyle(.red)
                } else if !selected.isEmpty {
                    Text("\(selected.reduce(0) { $0 + $1.files }) documents, \(selected.reduce(0) { $0 + $1.pages }) pages. Loading them costs about \(cost(selected.reduce(0) { $0 + $1.characters })), then they stay ready for the time above. A part is cheaper than the whole class. Long reading is only used when you choose it. Tap a circle below to choose a class, or its name to see its PDFs.\n\nSmall parts are loaded early, when you open the camera or gallery: \(EarlyLoads.today) of \(EarlyLoads.dailyLimit) early loads used today.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        ForEach(years, id: \.self) { year in
            Section {
                ForEach(semesters(in: year), id: \.self) { semester in
                    Text("Semester \(semester)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .listRowSeparator(.hidden)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(courses(year, semester), id: \.self) { courseRow($0) }
                }
            } header: {
                // Stays at the top while its semesters scroll under it.
                Text("Year \(year)")
                    .font(.title2.bold())
                    .foregroundStyle(Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(.systemBackground))
                    .listRowInsets(EdgeInsets())
            }
        }
    }

    private func courseRow(_ name: String) -> some View {
        HStack(spacing: 12) {
            Button { choose(name) } label: {
                Image(systemName: name == course ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(name == course ? AnyShapeStyle(.tint) : AnyShapeStyle(.gray))
                    .frame(width: 36, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Use \(name) for answers")
            NavigationLink { CourseView(course: name) } label: { row(name) }
                .foregroundStyle(name == course ? Color.primary : .gray)
        }
        .opacity(name == course ? 1 : 0.7)
    }

    @ViewBuilder private var local: some View {
        Section {
            keepReady
        } header: {
            Text("Used for answers")
        } footer: {
            Group {
                if store.isReading {
                    Text("Reading the PDFs…")
                } else if store.materials.isEmpty {
                    Text("Add PDFs with the plus button. Until then nothing can be checked with This iPhone.")
                } else {
                    Text("All PDFs below, \(store.totalPages) pages. Loading them costs about \(cost(localCharacters)), then they stay ready for the time above. Their text is sent with the pictures and not kept on the server.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        Section("PDFs on this iPhone") {
            ForEach(store.materials) { material in
                Button { preview = material.url } label: { row(material) }
                    .buttonStyle(.plain)
            }
            .onDelete { offsets in
                offsets.map { store.materials[$0] }.forEach(store.remove)
            }
        }
    }

    private var keepReady: some View {
        Picker("Keep ready for", selection: $cache) {
            Text("5 minutes").tag("5m")
            Text("1 hour").tag("1h")
        }
    }

    private func cost(_ characters: Int) -> String {
        String(format: "$%.2f", max(0.01, Double(CheckSettings.tokens(characters)) * (cache == "1h" ? 4 : 2.5) / 1_000_000))
    }

    private func choose(_ name: String) {
        guard name != course else { return }
        course = name
        chapter = ""
    }

    private func courses(_ year: Int, _ semester: Int) -> [String] {
        Set(chapters.filter { $0.year == year && $0.semester == semester }.map(\.course)).sorted()
    }

    private func row(_ name: String) -> some View {
        let all = chapters.filter { $0.course == name }
        return HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                Text("\(all.reduce(0) { $0 + $1.files }) documents · \(all.reduce(0) { $0 + $1.pages }) pages")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)   // not a shade of the row's gray
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    private func row(_ material: Material) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.richtext")
                .font(.title2)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 3) {
                Text(material.name).lineLimit(2)
                Text("\(material.pages) pages · \(Int64(material.bytes).formatted(.byteCount(style: .file)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    private func saveSize() {
        if !selected.isEmpty { characters = selected.reduce(0) { $0 + $1.characters } }
    }

    private func load() async {
        do {
            chapters = try await ServerClient.chapters()
            serverError = nil
            UserDefaults.standard.set(try? JSONEncoder().encode(chapters), forKey: Self.savedKey)
            // Parts can be renamed on the server.
            if !parts.isEmpty, selected.isEmpty { chapter = "" }
            saveSize()
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            serverError = error.localizedDescription
        }
    }

    /// The last list, so a class can be chosen without waiting.
    private static let savedKey = "classes"
    private static var saved: [Chapter] {
        UserDefaults.standard.data(forKey: savedKey).flatMap { try? JSONDecoder().decode([Chapter].self, from: $0) } ?? []
    }
}

/// The documents of one class on the server, by part. Tapping one downloads and opens it.
private struct CourseView: View {
    let course: String
    @State private var files: [CloudFile]?
    @State private var problem: String?
    @State private var loading: String?
    @State private var preview: URL?
    @State private var search = ""

    private var shown: [CloudFile] {
        (files ?? []).filter { search.isEmpty || $0.name.localizedStandardContains(search) }
    }
    /// "Curs", "Seminar" and so on, then all the long reading together.
    private var groups: [(title: String, files: [CloudFile])] {
        let main = shown.filter { !$0.optional }, long = shown.filter(\.optional)
        return Dictionary(grouping: main, by: \.chapter).sorted { $0.key < $1.key }.map { ($0.key, sorted($0.value)) }
            + (long.isEmpty ? [] : [("Long reading", sorted(long))])
    }

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.files) { file in
                        Button { open(file) } label: { row(file) }
                            .buttonStyle(.plain)
                            .disabled(file.pdfBytes == nil || loading != nil)
                    }
                }
            }
        }
        .overlay { if files == nil, problem == nil { ProgressView() } }
        .navigationTitle(course)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search)
        .task { if files == nil { await load() } }
        .refreshable { await load() }
        .quickLookPreview($preview)
    }

    private func sorted(_ files: [CloudFile]) -> [CloudFile] {
        files.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func row(_ file: CloudFile) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.richtext").font(.title2).foregroundStyle(file.pdfBytes == nil ? .gray : .red)
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).lineLimit(3)
                Text("\(file.pages) pages · " + (file.pdfBytes.map { Int64($0).formatted(.byteCount(style: .file)) } ?? "text only"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if loading == file.id { ProgressView() }
        }
        .contentShape(Rectangle())
    }

    private func open(_ file: CloudFile) {
        loading = file.id
        Task {
            defer { loading = nil }
            do {
                preview = try await ServerClient.pdf(file, of: course)
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func load() async {
        do {
            files = try await ServerClient.files(of: course)
            problem = nil
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            problem = error.localizedDescription
        }
    }
}
