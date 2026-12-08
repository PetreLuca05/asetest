import SwiftUI

/// The pen's live feed. Take pictures with volume down or the pill, then send them together.
/// The answer opens full screen (see RootView's .fullScreenCover).
struct LiveView: View {
    @ObservedObject var vm: CaptureViewModel

    var body: some View {
        ZStack(alignment: .bottom) {
            MJPEGView(stream: vm.stream)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                PendingPictures(vm: vm)
                SelectedChapter()
                pill
            }
            .padding(.horizontal)
            .padding(.bottom, 16)
        }
        .background(Color.black)
        // Invisible host for the hardware buttons.
        .overlay(CaptureButtons(take: vm.takePen, send: vm.sendPending))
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
                    .lineLimit(5)
                Label("Volume down: picture. Volume up: send", systemImage: "speaker.wave.2.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(action: vm.takePen) {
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
}

/// Volume down, or Camera Control with the phone's camera, takes a picture. Volume up sends them.
struct CaptureButtons: View {
    let take: () -> Void
    let send: () -> Void

    var body: some View {
        VolumeButtons { press in
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            switch press {
            case .down, .holdDown: take()
            case .up, .holdUp:     send()
            }
        }
        .allowsHitTesting(false)
    }
}

/// The pictures taken so far, with Send. Tap one to remove it.
struct PendingPictures: View {
    @ObservedObject var vm: CaptureViewModel

    var body: some View {
        if !vm.pending.isEmpty {
            HStack(spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(vm.pending.enumerated()), id: \.element.id) { index, picture in
                            Button { vm.removePending(at: index) } label: {
                                Image(uiImage: picture.image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 46, height: 60)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(alignment: .topTrailing) {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.footnote)
                                            .foregroundStyle(.white, .black.opacity(0.7))
                                            .padding(2)
                                    }
                            }
                            .accessibilityLabel("Remove picture \(index + 1)")
                        }
                    }
                }
                Button(action: vm.sendPending) {
                    VStack(spacing: 1) {
                        Label("Send \(vm.pending.count)", systemImage: "paperplane.fill")
                            .font(.subheadline.weight(.semibold))
                        // Rises when the material is no longer loaded, so it is kept up to date.
                        TimelineView(.periodic(from: .now, by: 10)) { _ in
                            if let cost = vm.pendingCost { Text(cost).font(.caption2).monospacedDigit() }
                        }
                    }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(.white, in: Capsule())
                        .foregroundStyle(.black)
                }
                .disabled(vm.status == .reading)
            }
            .padding(10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        }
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
