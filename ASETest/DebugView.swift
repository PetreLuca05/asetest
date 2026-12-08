import SwiftUI
import PhotosUI

/// Try the app without the pen: use the phone camera or a photo from the gallery.
struct DebugView: View {
    @ObservedObject var vm: CaptureViewModel
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var showsGallery = false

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
                SelectedChapter()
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

                    Button(action: vm.capturePhone) {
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
        .background(Color.black)
        // Camera Control / volume buttons take the picture, as in the Camera app.
        .overlay(VolumeButtonCapture { vm.capturePhone() }.allowsHitTesting(false))
        .photosPicker(isPresented: $showsGallery, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil   // so the same photo can be picked again
            Task { await vm.upload(item) }
        }
        .onAppear { vm.prepareMaterial() }
        .whileOnScreen(start: vm.startPhone, stop: vm.stopPhone)
    }
}
