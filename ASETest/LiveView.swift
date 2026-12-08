import SwiftUI

/// The pen's live feed. Take the picture with a volume button or the pill.
/// The answer opens full screen (see RootView's .fullScreenCover).
struct LiveView: View {
    @ObservedObject var vm: CaptureViewModel
    @State private var toast: Toast?

    private struct Toast: Equatable {
        let id = UUID()   // a repeat press restarts the timer
        let text: String
        let icon: String
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            MJPEGView(stream: vm.stream)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                if let toast {
                    Label(toast.text, systemImage: toast.icon)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .allowsHitTesting(false)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                SelectedChapter()
                pill
            }
            .padding(.horizontal)
            .padding(.bottom, 16)
        }
        .background(Color.black)
        // Invisible host for the hardware buttons.
        .overlay(VolumeButtonCapture { volumePressed() }.allowsHitTesting(false))
        .animation(.easeOut(duration: 0.2), value: toast)
        .task(id: toast) {
            guard toast != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { toast = nil }
        }
        // The app opens on this tab, so wait until the pen is really there.
        .onReceive(vm.stream.$isConnected.removeDuplicates()) { if $0 { vm.prepareMaterial() } }
        .whileOnScreen(start: vm.startPen, stop: vm.stopPen)
    }

    private var pill: some View {
        HStack(spacing: 12) {
            Circle().fill(dotColor).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(vm.status.label)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Label("Press a volume button or tap", systemImage: "speaker.wave.2.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(action: vm.capturePen) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 3)
                    if vm.status == .reading {
                        ProgressView().tint(.white)
                    } else {
                        Circle().fill(.white).padding(5)
                    }
                }
                .frame(width: 52, height: 52)
            }
            .disabled(vm.status == .reading)
            .accessibilityLabel("Take picture")
        }
        .foregroundStyle(.white)
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private var dotColor: Color {
        switch vm.status {
        case .waiting:  return .yellow
        case .reading:  return .blue
        case .response: return .green
        case .error:    return .red
        }
    }

    private func volumePressed() {
        if vm.status == .reading {
            toast = Toast(text: "Still reading the last picture", icon: "hourglass")
            return
        }
        vm.capturePen()
        // Moves to .reading only if there was something to send.
        toast = vm.status == .reading
            ? Toast(text: "Picture captured", icon: "checkmark.circle.fill")
            : Toast(text: vm.errorText ?? "Nothing captured", icon: "exclamationmark.triangle.fill")
    }
}

/// What the next check uses, and whether it is loaded before there is a picture.
struct SelectedChapter: View {
    @AppStorage(CheckSettings.chapterKey) private var chapter = ""

    var body: some View {
        VStack(spacing: 2) {
            Label(chapter.isEmpty ? "All chapters" : chapter, systemImage: "books.vertical")
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            if chapter.isEmpty {
                Text("Loads when you send a picture")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .allowsHitTesting(false)
    }
}
