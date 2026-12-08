import SwiftUI

/// The extra time iOS gives the app to finish a check after it leaves the screen,
/// usually around half a minute.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    /// `onExpire` must call end() soon, or iOS kills the app.
    func begin(onExpire: @escaping @MainActor () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: "check") {
            MainActor.assumeIsolated { onExpire() }
        }
    }

    /// Safe to call more than once.
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

extension View {
    /// Runs something, like a camera, only while this view is on screen and the app
    /// is in the foreground.
    func whileOnScreen(isCovered: Bool = false, start: @escaping () -> Void, stop: @escaping () -> Void) -> some View {
        modifier(WhileOnScreen(isCovered: isCovered, start: start, stop: stop))
    }
}

private struct WhileOnScreen: ViewModifier {
    let isCovered: Bool
    let start: () -> Void
    let stop: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var isVisible = false
    @State private var isPaused = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                isVisible = true
                isPaused = false
                start()
            }
            .onDisappear {
                isVisible = false
                stop()
            }
            .onChange(of: isCovered) { _, isCovered in
                guard isVisible, !isPaused else { return }
                isCovered ? stop() : start()
            }
            .onChange(of: phase) { _, phase in
                guard isVisible else { return }
                if phase == .background {
                    isPaused = true
                    stop()
                } else if phase == .active, isPaused {
                    isPaused = false
                    if !isCovered { start() }
                }
            }
    }
}
