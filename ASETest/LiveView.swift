import SwiftUI

/// Mode 1 — live feed with an on-screen Capture button.
struct LiveView: View {
    @ObservedObject var vm: CaptureViewModel

    var body: some View {
        ZStack(alignment: .bottom) {
            MJPEGView(stream: vm.stream)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                if vm.status == .reading {
                    ProgressView().tint(.white)
                }
                if !vm.answer.isEmpty {
                    ScrollView {
                        Text(vm.answer)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    .frame(maxHeight: 220)
                    .background(.black.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal)
                }

                Button(action: vm.capture) {
                    Text(vm.status == .reading ? "Reading…" : "Capture")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(.white)
                        .foregroundStyle(.black)
                        .clipShape(Capsule())
                }
                .disabled(vm.status == .reading)
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
        }
        .background(Color.black)
    }
}
