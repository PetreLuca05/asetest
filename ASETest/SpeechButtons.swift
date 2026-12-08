import AppIntents
import SwiftUI

// The hardware buttons do three things: take a picture (CaptureButtons), next question and
// previous question. Everything else is only on screen.

extension View {
    /// Volume up and down go to the next and previous question while this view is on screen.
    func questionButtons() -> some View { modifier(QuestionButtons()) }
}

private struct QuestionButtons: ViewModifier {
    @ObservedObject private var player = SpeechPlayer.shared

    func body(content: Content) -> some View {
        content
            .overlay {
                VolumeButtons(level: { player.systemVolume }, shownLevel: player.systemVolume, isQuick: true) { press in
                    KeepAwake.extendControls()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    player.step(press == .up ? 1 : -1)
                }
                .allowsHitTesting(false)
            }
            .whileOnScreen(start: KeepAwake.extendControls, stop: KeepAwake.endControls)
    }
}

/// For the Action button, assigned in iOS Settings.
struct NextQuestionIntent: AppIntent {
    /// Its first name, so an Action button that was already set up keeps working.
    static let persistentIdentifier = "NextSettingIntent"
    static let title: LocalizedStringResource = "Next question"
    static let description = IntentDescription("Reads the next question.")
    static let openAppWhenRun = true   // the voice only works in the open app

    @MainActor func perform() async throws -> some IntentResult {
        SpeechPlayer.shared.step(1)
        return .result()
    }
}

struct ReadingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextQuestionIntent(), phrases: ["Next question in \(.applicationName)"],
                    shortTitle: "Next question", systemImageName: "forward.end")
    }
}
