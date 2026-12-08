import SwiftUI
import UserNotifications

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

/// Says that a check ended while the app was in the background, never what the
/// answers are. Everything else works the same if notifications are refused.
final class Notifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// The capture whose notification was tapped.
    @Published var openedID: UUID?

    private var center: UNUserNotificationCenter { .current() }

    /// Has to run before the app finishes launching, or a tap that starts it is lost.
    func listen() { center.delegate = self }

    /// iOS only shows the question the first time.
    func askPermission() {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(_ text: String, for id: UUID, then done: @escaping @MainActor () -> Void) {
        let content = UNMutableNotificationContent()
        content.body = text
        content.sound = .default
        content.userInfo = ["capture": id.uuidString]
        center.add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil)) { _ in
            Task { @MainActor in done() }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = (response.notification.request.content.userInfo["capture"] as? String).flatMap(UUID.init)
        DispatchQueue.main.async {
            self.openedID = id
            completionHandler()
        }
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
