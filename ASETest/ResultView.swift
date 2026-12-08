import SwiftUI
import PhotosUI

/// A conversation, shown full screen as soon as a picture is sent: the pictures and their
/// answers, filled in while they arrive. More pictures can be added below.
struct ResultView: View {
    @ObservedObject var capture: Capture
    @ObservedObject var vm: CaptureViewModel
    @ObservedObject private var player = SpeechPlayer.shared
    @Environment(\.dismiss) private var dismiss
    @State private var preview: Preview?
    @State private var camera: Camera?
    @State private var showsGallery = false
    @State private var picked: [PhotosPickerItem] = []

    private struct Preview: Identifiable {
        let id = UUID()
        let image: UIImage
    }
    private enum Camera: Identifiable {
        case pen, phone
        var id: Self { self }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        ForEach(capture.batches) { batch in
                            if batch.id > 0 { Divider() }
                            pictures(batch).id(Self.anchor(batch.id))
                            answers(batch)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Follows the voice from question to question.
                .onReceive(player.progress.$itemID.removeDuplicates()) { id in
                    guard let id, player.captureID == capture.id else { return }
                    withAnimation { scroll.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.3)) }
                }
                // Pictures were added: back from the camera, to where their answers will be.
                .onChange(of: capture.batches.count) { _, count in
                    camera = nil
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        withAnimation { scroll.scrollTo(Self.anchor(count - 1), anchor: .top) }
                    }
                }
            }
            .navigationTitle(capture.isSample ? "Test" : "Answers")
            .fullScreenCover(item: $preview) { ImagePreview(image: $0.image) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                if !capture.isSample {
                    ToolbarItem(placement: .topBarTrailing) { addMenu }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let problem = vm.pictureProblem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .padding(10)
                            .background(.bar, in: RoundedRectangle(cornerRadius: 12))
                    }
                    PendingPictures(vm: vm).padding(.horizontal)
                    SpeechBar()
                }
            }
        }
        .questionButtons()
        .fullScreenCover(item: $camera) { camera in
            NavigationStack {
                Group {
                    switch camera {
                    case .pen:   LiveView(vm: vm, user: .conversation)
                    case .phone: DebugView(vm: vm, user: .conversation)
                    }
                }
                .navigationTitle("Add pictures")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close") { self.camera = nil }
                    }
                }
            }
        }
        .photosPicker(isPresented: $showsGallery, selection: $picked, maxSelectionCount: ServerClient.maxPictures,
                      selectionBehavior: .ordered, matching: .images)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []   // so the same photos can be picked again
            Task { await vm.upload(items) }
        }
        .onAppear { SpeechPlayer.shared.load(capture) }
    }

    private static func anchor(_ batch: Int) -> String { "batch \(batch)" }

    private var addMenu: some View {
        Menu {
            Button("Pen", systemImage: "pencil") { open(.pen) }
            Button("Phone", systemImage: "iphone") { open(.phone) }
            Button("Gallery", systemImage: "photo.on.rectangle") {
                vm.prepareMaterial()
                showsGallery = true
            }
        } label: {
            Label("Add pictures", systemImage: "plus").foregroundStyle(.white)
        }
        // iOS's own tinted toolbar button.
        .menuStyle(.button)
        .buttonStyle(.borderedProminent)
        .tint(.blue)
        .disabled(vm.status == .reading)
    }

    private func open(_ new: Camera) {
        player.silence()
        camera = new
    }

    /// Kept small so the first answers are visible without scrolling.
    private func pictures(_ batch: Capture.Batch) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(batch.images.indices, id: \.self) { index in
                    Button { preview = Preview(image: batch.images[index]) } label: {
                        Image(uiImage: batch.images[index])
                            .resizable()
                            .scaledToFit()
                            .frame(height: 140)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show picture \(index + 1) full screen")
                }
            }
        }
        .defaultScrollAnchor(batch.images.count == 1 ? .center : .leading)
    }

    @ViewBuilder private func answers(_ batch: Capture.Batch) -> some View {
        let items = capture.items(in: batch.id)
        let isLoading = capture.running == batch.id

        if isLoading, capture.isCold || capture.isLong {
            Label(capture.isCold
                  ? "Keep the app open. The material has to be loaded first, so this check can take over 30 seconds, and iOS may stop it if you leave."
                  : "Keep the app open. This is a long check, and iOS may stop it if you leave.",
                  systemImage: "hourglass")
                .font(.subheadline)
                .foregroundStyle(.orange)
        }

        ForEach(items) { item in
            AnswerRow(item: item, isOpenInPlayer: player.captureID == capture.id)
                .id(item.id)
        }

        if isLoading {
            HStack(spacing: 10) {
                ProgressView()
                if items.isEmpty {
                    Text("Reading your test…").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
        }
        if batch.isInterrupted {
            Label("Interrupted before all answers were ready", systemImage: "pause.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)
        }
        if let error = batch.error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.red)
        }
        if !isLoading, batch.isInterrupted || batch.error != nil {
            VStack(alignment: .leading, spacing: 6) {
                Button("Retry", systemImage: "arrow.clockwise") { vm.retry(capture, batch: batch.id) }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.status == .reading)
                Text(capture.isSample ? "Runs the free test again."
                     : batch.images.count == 1 ? "Sends this picture again and is charged as a new check."
                     : "Sends these \(batch.images.count) pictures again and is charged as a new check.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Question, answer, confidence. Tapping it shows where the answer comes from.
private struct AnswerRow: View {
    let item: AnswerItem
    let isOpenInPlayer: Bool
    @ObservedObject private var progress = SpeechPlayer.shared.progress
    @AppStorage(SpeechPlayer.answersOnlyKey) private var answersOnly = false
    @State private var showsSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { showsSource.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    ReadingText(text: item.question, progress: isRead && !answersOnly ? progress.question : nil)
                        .font(.subheadline)
                        .foregroundStyle(isRead && !answersOnly ? .primary : .secondary)
                    answer
                    if !details.isEmpty {
                        Text(verbatim: details)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasSource)
            .accessibilityHint(hasSource ? "Shows the source" : "")
            .contextMenu {
                Button("Copy answer", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = item.answer
                }
            }
            if showsSource, hasSource { source }
        }
        // The question being read. Drawn around the row, so the text doesn't move.
        .background {
            if isRead {
                Rectangle()
                    .fill(.tint.opacity(0.16))
                    .overlay(alignment: .leading) { Rectangle().fill(.tint).frame(width: 4) }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, -12)
                    .padding(.vertical, -10)
            }
        }
    }

    @ViewBuilder private var answer: some View {
        switch item.label {
        case .searching:
            HStack(spacing: 8) {
                ProgressView()
                Text("Not in your material, looking elsewhere…").foregroundStyle(.secondary)
            }
            .font(.subheadline)
        case .failed:
            Text("No answer came back. Send the picture again.")
                .font(.subheadline)
                .foregroundStyle(.red)
        case .material, .general, .web:
            if !item.answer.isEmpty {
                ReadingText(text: item.answer, progress: isRead ? progress.answer : nil)
                    .font(.title3.weight(.semibold))
            }
        }
    }

    private var isRead: Bool { isOpenInPlayer && progress.itemID == item.id }

    private var details: String {
        guard let confidence = item.confidence else { return "" }
        let origin = switch item.label {
        case .material: " · Material"
        case .general:  " · General knowledge"
        case .web:      " · Web"
        case .searching, .failed: ""
        }
        return "\(confidence)% - confidence" + origin
    }

    private var hasSource: Bool {
        switch item.label {
        case .material:           return !item.answer.isEmpty && item.source.status != .none
        case .general, .web:      return true
        case .searching, .failed: return false
        }
    }

    private var source: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch item.label {
            case .general:
                Text("Not in your material. Answered from general knowledge, without a source.")
            case .web:
                ForEach(item.source.links ?? [], id: \.url) { link in
                    if let url = URL(string: link.url) { Link(link.title, destination: url) }
                }
            default:
                if let file = item.source.file, let page = item.source.page {
                    Text(verbatim: "\(file), page \(page)").fontWeight(.semibold)
                }
                if let quote = item.source.quote, !quote.isEmpty {
                    Text(verbatim: "„\(quote)”").italic().textSelection(.enabled)
                }
                status
            }
        }
        .font(.footnote)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var status: some View {
        switch item.source.status {
        case .checking:
            Label("Checking source…", systemImage: "hourglass").foregroundStyle(.secondary)
        case .verified:
            Label("Verified: the quote is on this page", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .unverified:
            Label("Unverified: the quote wasn't found on this page", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .none:
            EmptyView()
        }
    }
}
