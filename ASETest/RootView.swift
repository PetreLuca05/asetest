import SwiftUI

struct RootView: View {
    @StateObject private var vm = CaptureViewModel()
    @ObservedObject private var notifier = Notifier.shared

    var body: some View {
        tabs
        .preferredColorScheme(.dark)
        // Native full-screen presentation for Claude's answer.
        .fullScreenCover(item: $vm.presentedCapture) { capture in
            ResultView(capture: capture, canRetry: vm.status != .reading) { vm.retry(capture) }
        }
        .onChange(of: notifier.openedID, initial: true) { _, id in
            guard let id else { return }
            notifier.openedID = nil
            vm.open(id)
        }
    }

    @ViewBuilder private var tabs: some View {
        if #available(iOS 18.0, *) {
            TabView {
                Tab("Live", systemImage: "camera") { LiveView(vm: vm) }
                Tab("Debug", systemImage: "ladybug") { DebugView(vm: vm) }
                Tab("History", systemImage: "clock") { HistoryView(vm: vm) }
                Tab("Controls", systemImage: "slider.horizontal.3") { ControlsView() }
                // The search role is what makes iOS 26+ draw this as its own
                // button to the right of the tab bar.
                Tab("Memory", systemImage: "books.vertical", role: .search) {
                    MemoryView(store: vm.memory)
                }
            }
        } else {
            TabView {
                LiveView(vm: vm)
                    .tabItem { Label("Live", systemImage: "camera") }
                DebugView(vm: vm)
                    .tabItem { Label("Debug", systemImage: "ladybug") }
                HistoryView(vm: vm)
                    .tabItem { Label("History", systemImage: "clock") }
                ControlsView()
                    .tabItem { Label("Controls", systemImage: "slider.horizontal.3") }
                MemoryView(store: vm.memory)
                    .tabItem { Label("Memory", systemImage: "books.vertical") }
            }
        }
    }
}
