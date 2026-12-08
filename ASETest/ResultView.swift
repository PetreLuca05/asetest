import SwiftUI

/// The answers, shown full screen as soon as a picture is sent and filled
/// in while they arrive.
struct ResultView: View {
    @ObservedObject var capture: Capture
    let canRetry: Bool
    let onRetry: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: Preview?

    private struct Preview: Identifiable { let id: Int }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Kept small so the first answers are visible without scrolling.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(capture.images.indices, id: \.self) { index in
                                Button { preview = Preview(id: index) } label: {
                                    Image(uiImage: capture.images[index])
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
                    .defaultScrollAnchor(capture.images.count == 1 ? .center : .leading)

                    if capture.isLoading, capture.isCold || capture.isLong {
                        Label(capture.isCold
                              ? "Keep the app open. The material has to be loaded first, so this check can take over 30 seconds, and iOS may stop it if you leave."
                              : "Keep the app open. This is a long check, and iOS may stop it if you leave.",
                              systemImage: "hourglass")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }

                    ForEach(capture.items) { item in
                        AnswerRow(item: item)
                    }

                    if capture.isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            if capture.items.isEmpty {
                                Text("Reading your test…").foregroundStyle(.secondary)
                            }
                        }
                        .font(.subheadline)
                    }
                    if capture.isInterrupted {
                        Label("Interrupted before all answers were ready", systemImage: "pause.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                    if let error = capture.error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                    if !capture.isLoading, capture.isInterrupted || capture.error != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Button("Retry", systemImage: "arrow.clockwise", action: onRetry)
                                .buttonStyle(.borderedProminent)
                                .disabled(!canRetry)
                            Text("Sends the picture again and is charged as a new check.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Answers")
            .fullScreenCover(item: $preview) { ImagePreview(image: capture.images[$0.id]) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { SpeechBar() }
        }
        .speechButtons()
        .onAppear { if !capture.isLoading { SpeechPlayer.shared.load(capture) } }
    }
}

/// Question, answer, confidence. Tapping it shows where the answer comes from.
private struct AnswerRow: View {
    let item: AnswerItem
    @State private var showsSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { showsSource.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.question)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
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
                Text(item.answer).font(.title3.weight(.semibold))
            }
        }
    }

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
