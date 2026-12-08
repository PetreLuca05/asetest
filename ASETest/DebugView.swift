import SwiftUI
import PhotosUI

/// Try the app without the pen: use the phone camera or a photo from the gallery.
struct DebugView: View {
    @ObservedObject var vm: CaptureViewModel
    var user = CaptureViewModel.CameraUser.tab
    @State private var picked: [PhotosPickerItem] = []
    @State private var showsGallery = false
    @State private var showsMemory = false

    var body: some View {
        ZStack(alignment: .bottom) {
            PhoneCameraView(camera: vm.phoneCamera)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                if let err = vm.errorText {
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(.red.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
                }
                PhoneCameraControls(controls: vm.phoneCamera.controls)
                PendingPictures(vm: vm)
                HStack(spacing: 12) {
                    Button {
                        vm.prepareMaterial()
                        showsGallery = true
                    } label: {
                        Image(systemName: "photo.on.rectangle")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: 54, height: 54)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("Upload from gallery")

                    Button(action: vm.takePhone) {
                        Text(vm.status == .reading ? "Reading…" : "Capture")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(.white, in: Capsule())
                            .foregroundStyle(.black)
                    }
                }
                .disabled(vm.status == .reading)
            }
            .padding(.horizontal)
            .padding(.bottom, 16)
        }
        .overlay(alignment: .top) { CameraTopBar(vm: vm, user: user, showsMemory: $showsMemory).padding(.horizontal).padding(.top, 8) }
        .background(Color.black)
        .overlay { if !showsMemory { CaptureButtons(take: vm.takePhone) } }
        .photosPicker(isPresented: $showsGallery, selection: $picked, maxSelectionCount: ServerClient.maxPictures,
                      selectionBehavior: .ordered, matching: .images)
        // With several allowed, this changes once: when the gallery is closed with Add.
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []   // so the same photos can be picked again
            Task { await vm.upload(items) }
        }
        .onAppear { vm.prepareMaterial() }
        // The tab's camera is off under the answers.
        .whileOnScreen(isCovered: user == .tab && vm.presentedCapture != nil,
                       start: { vm.startPhone(for: user) }, stop: { vm.stopPhone(for: user) })
    }
}
