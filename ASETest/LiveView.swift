import SwiftUI

/// Mode 1 — live feed with an on-screen Capture button.
/// The answer opens full screen (see RootView's .fullScreenCover).
struct LiveView: View {
    @ObservedObject var vm: CaptureViewModel

    var body: some View {
        ZStack(alignment: .bottom) {
            MJPEGView(stream: vm.stream)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                if let err = vm.errorText {
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(.red.opacity(0.75), in: Capsule())
                }
                if vm.status == .reading {
                    ProgressView().tint(.white)
                }
                Button(action: vm.capture) {
                    Text(vm.status == .reading ? "Reading…" : "Capture")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(.white, in: Capsule())
                        .foregroundStyle(.black)
                }
                .disabled(vm.status == .reading)
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
        }
        .background(Color.black)
    }
}
