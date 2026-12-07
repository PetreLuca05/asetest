import SwiftUI

/// Mode 2 — status bar at the top, capture triggered by a volume button.
struct VolumeView: View {
    @ObservedObject var vm: CaptureViewModel

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            MJPEGView(stream: vm.stream)
            if !vm.answer.isEmpty {
                ScrollView {
                    Text(vm.answer)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .frame(maxHeight: 240)
                .background(.black)
            }
        }
        .background(Color.black)
        // Invisible host for the hardware-button interaction.
        .overlay(
            VolumeButtonCapture { vm.capture() }
                .allowsHitTesting(false)
                .frame(width: 1, height: 1)
                .opacity(0.01)
        )
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            Circle().fill(dotColor).frame(width: 12, height: 12)
            Text(vm.status.label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
            Spacer()
        }
        .padding()
        .background(Color.black)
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
