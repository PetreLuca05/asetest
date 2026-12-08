import SwiftUI

struct RootView: View {
    @StateObject private var vm = CaptureViewModel()

    var body: some View {
        tabs
        .preferredColorScheme(.dark)
        // Native full-screen presentation for Claude's answer.
        .fullScreenCover(item: $vm.presentedCapture) { capture in
            ResultView(capture: capture, vm: vm)
        }
    }

    @ViewBuilder private var tabs: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $vm.tab) {
                Tab("Pen", systemImage: "pencil", value: CaptureViewModel.AppTab.pen) { LiveView(vm: vm) }
                Tab("Phone", systemImage: "iphone", value: CaptureViewModel.AppTab.phone) { DebugView(vm: vm) }
                Tab("Chats", systemImage: "bubble.left.and.bubble.right", value: CaptureViewModel.AppTab.chats) { HistoryView(vm: vm) }
                Tab("Controls", systemImage: "slider.horizontal.3", value: CaptureViewModel.AppTab.controls) { ControlsView(canTest: vm.status != .reading, onTest: vm.runTest) }
                // The search role is what makes iOS 26+ draw this as its own
                // button to the right of the tab bar.
                Tab("Memory", systemImage: "books.vertical", value: CaptureViewModel.AppTab.memory, role: .search) {
                    MemoryView(store: vm.memory)
                }
            }
        } else {
            TabView(selection: $vm.tab) {
                LiveView(vm: vm)
                    .tabItem { Label("Pen", systemImage: "pencil") }
                    .tag(CaptureViewModel.AppTab.pen)
                DebugView(vm: vm)
                    .tabItem { Label("Phone", systemImage: "iphone") }
                    .tag(CaptureViewModel.AppTab.phone)
                HistoryView(vm: vm)
                    .tabItem { Label("Chats", systemImage: "bubble.left.and.bubble.right") }
                    .tag(CaptureViewModel.AppTab.chats)
                ControlsView(canTest: vm.status != .reading, onTest: vm.runTest)
                    .tabItem { Label("Controls", systemImage: "slider.horizontal.3") }
                    .tag(CaptureViewModel.AppTab.controls)
                MemoryView(store: vm.memory)
                    .tabItem { Label("Memory", systemImage: "books.vertical") }
                    .tag(CaptureViewModel.AppTab.memory)
            }
        }
    }
}
