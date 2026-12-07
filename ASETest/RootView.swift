import SwiftUI

struct RootView: View {
    @StateObject private var vm = CaptureViewModel()

    var body: some View {
        TabView {
            LiveView(vm: vm)
                .tabItem { Label("Live", systemImage: "camera") }

            VolumeView(vm: vm)
                .tabItem { Label("Volume", systemImage: "bolt") }
        }
        .preferredColorScheme(.dark)
        .onAppear { vm.startStream(Config.defaultStreamURL) }
        .onDisappear { vm.stopStream() }
    }
}
