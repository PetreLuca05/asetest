import AppIntents
@preconcurrency import AVFoundation
import SwiftUI

// How the buttons control the reading:
//  Action button          next setting (assigned to NextSettingIntent in iOS Settings)
//  Volume up / down       more / less of that setting
//  Camera Control slide   the same, if "Use Camera Control" is on
//  Hold volume up / down  next setting / play or pause, also only with the camera on
// iOS only passes Camera Control to apps whose camera is running, and reports its click
// as the same event as volume down.

extension View {
    /// Lets the buttons control the reading while this view is on screen.
    func speechButtons() -> some View { modifier(SpeechButtons()) }
}

private struct SpeechButtons: ViewModifier {
    @ObservedObject private var player = SpeechPlayer.shared
    @AppStorage(ButtonCamera.key) private var usesCamera = true
    @State private var host = UUID()

    func body(content: Content) -> some View {
        content
            .overlay {
                VolumeButtons(repeats: true, level: { player.systemVolume }, shownLevel: player.systemVolume, onPress: pressed)
                    .allowsHitTesting(false)
            }
            .whileOnScreen {
                KeepAwake.extendControls()
                ButtonCamera.shared.set(host, isOn: usesCamera)
            } stop: {
                KeepAwake.endControls()
                ButtonCamera.shared.set(host, isOn: false)
            }
            .onChange(of: usesCamera) { _, isOn in ButtonCamera.shared.set(host, isOn: isOn) }
            .onChange(of: player.paragraphs.count) { ButtonCamera.shared.updateControls() }
            .onChange(of: [player.index, player.speed, player.volume]) { ButtonCamera.shared.showValues() }
    }

    private func pressed(_ press: VolumePress) {
        KeepAwake.extendControls()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        switch press {
        case .up:       player.change(by: 1)
        case .down:     player.change(by: -1)
        case .holdUp:   player.nextSetting()
        case .holdDown: player.toggle()
        }
    }
}

/// Runs the phone's camera without using its picture, only so that iOS passes on
/// Camera Control. Off unless a screen with reading controls is open.
@MainActor
final class ButtonCamera: NSObject {
    static let shared = ButtonCamera()
    static let key = "speech uses camera control"

    private var hosts: Set<UUID> = []
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "button-camera")
    private var isConfigured = false
    private var pickers: [SpeechPlayer.Setting: Any] = [:]   // AVCaptureIndexPicker, iOS 18+

    func set(_ host: UUID, isOn: Bool) {
        if isOn { hosts.insert(host) } else { hosts.remove(host) }
        guard !hosts.isEmpty else {
            let session = session
            return queue.async { if session.isRunning { session.stopRunning() } }
        }
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video), !self.hosts.isEmpty else { return }
            if !self.isConfigured { self.configure() }
            guard self.isConfigured else { return }
            self.updateControls()
            let session = self.session
            self.queue.async { if !session.isRunning { session.startRunning() } }
        }
    }

    private func configure() {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        let output = AVCaptureVideoDataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else { return }
        session.beginConfiguration()
        // Only video, so the speech keeps its own audio setup.
        session.automaticallyConfiguresApplicationAudioSession = false
        if session.canSetSessionPreset(.low) { session.sessionPreset = .low }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        if #available(iOS 18.0, *), session.supportsControls { session.setControlsDelegate(self, queue: .main) }
        isConfigured = true
    }

    /// One slider each for question, speed and volume. The number of questions is fixed
    /// per slider, so they are made again when it changes.
    func updateControls() {
        guard #available(iOS 18.0, *), isConfigured, session.supportsControls else { return }
        session.beginConfiguration()
        session.controls.forEach(session.removeControl)
        pickers = [:]
        let player = SpeechPlayer.shared
        let levels = SpeechPlayer.levels.map(String.init)
        let questions = player.paragraphs.map(\.title)
        for (setting, titles) in [(SpeechPlayer.Setting.question, questions), (.speed, levels), (.volume, levels)] where !titles.isEmpty {
            let picker = AVCaptureIndexPicker(setting.title, symbolName: setting.icon, localizedIndexTitles: titles)
            picker.setActionQueue(.main) { index in
                MainActor.assumeIsolated {
                    KeepAwake.extendControls()
                    switch setting {
                    case .question: if index != player.index { player.go(to: index) }
                    case .speed:    if index + 1 != player.speed { player.setSpeed(index + 1) }
                    case .volume:   if index + 1 != player.volume { player.setVolume(index + 1) }
                    case .playback: break
                    }
                }
            }
            guard session.canAddControl(picker) else { continue }
            session.addControl(picker)
            pickers[setting] = picker
        }
        session.commitConfiguration()
        showValues()
    }

    /// Keeps the sliders in step with changes made elsewhere.
    func showValues() {
        guard #available(iOS 18.0, *) else { return }
        let player = SpeechPlayer.shared
        for (setting, value) in [(SpeechPlayer.Setting.question, player.index), (.speed, player.speed - 1), (.volume, player.volume - 1)] {
            guard let picker = pickers[setting] as? AVCaptureIndexPicker, value < picker.numberOfIndexes,
                  picker.selectedIndex != value else { continue }
            picker.selectedIndex = value
        }
    }
}

/// iOS only shows the Camera Control sliders when a delegate is set.
@available(iOS 18.0, *)
extension ButtonCamera: AVCaptureSessionControlsDelegate {
    nonisolated func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    nonisolated func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    nonisolated func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    nonisolated func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}

// MARK: Action button

struct NextSettingIntent: AppIntent {
    static let title: LocalizedStringResource = "Next reading control"
    static let description = IntentDescription("Chooses what the volume buttons change: question, speed, volume or play/pause.")
    static let openAppWhenRun = true   // the volume buttons only work in the open app

    @MainActor func perform() async throws -> some IntentResult {
        SpeechPlayer.shared.nextSetting()
        return .result()
    }
}

struct PlayPauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or pause reading"
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        SpeechPlayer.shared.toggle()
        return .result()
    }
}

struct ReadingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextSettingIntent(), phrases: ["Next reading control in \(.applicationName)"],
                    shortTitle: "Next control", systemImageName: "slider.horizontal.3")
        AppShortcut(intent: PlayPauseIntent(), phrases: ["Play or pause \(.applicationName)"],
                    shortTitle: "Play or pause", systemImageName: "playpause")
    }
}
