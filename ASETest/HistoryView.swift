import SwiftUI

/// Mode 3 — capture history, foldered by day with native collapsible
/// DisclosureGroups inside a List. Tapping a shot reopens its answer.
struct HistoryView: View {
    @ObservedObject var vm: CaptureViewModel

    var body: some View {
        NavigationStack {
            Group {
                if vm.history.isEmpty {
                    ContentUnavailableView(
                        "No chats yet",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text("Pictures you send and their answers show up here, grouped by day.")
                    )
                } else {
                    List {
                        ForEach(vm.historyGroups) { group in
                            DisclosureGroup {
                                ForEach(group.items) { item in
                                    Button { vm.presentedCapture = item } label: {
                                        HistoryRow(capture: item)
                                    }
                                    .buttonStyle(.plain)
                                }
                            } label: {
                                Label("\(group.label) · \(group.items.count)",
                                      systemImage: "folder")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                    }
                }
            }
            .navigationTitle("Chats")
        }
    }
}

private struct HistoryRow: View {
    @ObservedObject var capture: Capture

    private var title: String {
        capture.items.first?.question ?? capture.error ?? (capture.isLoading ? "Reading your test…" : "No answers yet")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(uiImage: capture.images[0])
                .resizable()
                .scaledToFill()
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 9))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(capture.date, style: .time)
                    if capture.images.count > 1 { Text("· \(capture.images.count) pictures") }
                    if capture.isLoading {
                        Text("· In progress")
                    } else if capture.isInterrupted {
                        Text("· Interrupted").foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}
