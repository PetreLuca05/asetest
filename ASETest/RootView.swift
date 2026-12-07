import SwiftUI

struct RootView: View {
    @StateObject private var vm = CaptureViewModel()

    var body: some View {
        TabView {
            LiveView(vm: vm)
                .tabItem { Label("Live", systemImage: "camera") }

            VolumeView(vm: vm)
                .tabItem { Label("Volume", systemImage: "speaker.wave.2") }

            HistoryView(vm: vm)
                .tabItem { Label("History", systemImage: "clock") }
        }
        .preferredColorScheme(.dark)
        .onAppear { vm.startStream(Config.defaultStreamURL) }
        .onDisappear { vm.stopStream() }
        // Native full-screen presentation for Claude's answer.
        .fullScreenCover(item: $vm.presentedCapture) { capture in
            ResultView(capture: capture)
        }
    }
}
