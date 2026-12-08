import SwiftUI
import AVKit
import MediaPlayer

enum VolumePress { case up, down, holdUp, holdDown }

/// Passes on presses of the volume buttons, two ways:
///  1. AVCaptureEventInteraction (iOS 17.2+), which also covers Camera Control: its
///     click arrives as `down`. iOS only delivers it while the iPhone's own camera is
///     running. Only this way can tell a hold from a press.
///  2. Watching the system volume, for the pen. Each press is undone straight
///     away, so the volume stays put and never hits an end stop.
/// When 1 handles a press the volume doesn't move, so 2 stays quiet.
/// Only works while the app is foreground with the screen on.
struct VolumeButtons: UIViewControllerRepresentable {
    /// Holding the button counts as many presses instead of one.
    var repeats = false
    /// The volume to keep, if not the one the user had. Asked again after every press.
    var level: (() -> Float)?
    /// The same value, so a change made on screen gets here.
    var shownLevel: Float?
    var onPress: (VolumePress) -> Void

    func makeUIViewController(context: Context) -> VolumeButtonController {
        let vc = VolumeButtonController()
        updateUIViewController(vc, context: context)
        return vc
    }

    func updateUIViewController(_ vc: VolumeButtonController, context: Context) {
        vc.onPress = onPress
        vc.level = level
        vc.shortestGap = repeats ? 0.1 : 0.5
        vc.applyLevel()
    }
}

final class VolumeButtonController: UIViewController {
    var onPress: (VolumePress) -> Void = { _ in }
    var level: (() -> Float)?
    var shortestGap = 0.5

    // Having an MPVolumeView on screen hides the system volume HUD, and its
    // slider is the only way to set the volume. Parked out of sight.
    private let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 100, height: 40))
    private var observation: NSKeyValueObservation?
    private var isVisible = false
    private var originalVolume: Float = 0.5
    private var baseline: Float = 0.5
    private var lastPress = Date.distantPast
    private var interaction: (any UIInteraction)?
    private var pressStart: Date?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(volumeView)
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction(
                primary: { [weak self] in self?.handle($0, press: .down, hold: .holdDown) },
                secondary: { [weak self] in self?.handle($0, press: .up, hold: .holdUp) })
            interaction.isEnabled = false
            view.addInteraction(interaction)
            self.interaction = interaction
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(startWatching),
                           name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(stopWatching),
                           name: UIApplication.willResignActiveNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
        setInteraction(enabled: true)
        startWatching()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        setInteraction(enabled: false)
        stopWatching()
    }

    /// Off while another screen covers this one, so only one of them reacts.
    private func setInteraction(enabled: Bool) {
        if #available(iOS 17.2, *) { (interaction as? AVCaptureEventInteraction)?.isEnabled = enabled }
    }

    @available(iOS 17.2, *)
    private func handle(_ event: AVCaptureEvent, press: VolumePress, hold: VolumePress) {
        switch event.phase {
        case .began:
            pressStart = Date()
        case .ended:
            let isHold = pressStart.map { Date().timeIntervalSince($0) > 0.6 } ?? false
            pressStart = nil
            pressed(isHold ? hold : press)
        default:
            pressStart = nil
        }
    }

    /// Follows a volume that was changed on screen.
    func applyLevel() {
        guard observation != nil, let wanted = level?(), abs(wanted - baseline) > 0.001 else { return }
        baseline = wanted
        setVolume(wanted)
    }

    @objc private func startWatching() {
        guard isVisible, observation == nil,
              UIApplication.shared.applicationState == .active else { return }
        AudioSession.activate()
        let audio = AVAudioSession.sharedInstance()
        originalVolume = audio.outputVolume
        // Leave room for a press in either direction.
        baseline = level?() ?? min(max(originalVolume, 0.1), 0.9)
        observation = audio.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let volume = change.newValue else { return }
            DispatchQueue.main.async { self?.volumeChanged(to: volume) }
        }
        // MPVolumeView needs a moment on screen before its slider works.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.observation != nil, self.baseline != self.originalVolume else { return }
            self.setVolume(self.baseline)
        }
    }

    @objc private func stopWatching() {
        guard observation != nil else { return }
        observation = nil
        if baseline != originalVolume { setVolume(originalVolume) }
    }

    private func volumeChanged(to volume: Float) {
        // One press moves 1/16; anything smaller is our own reset arriving.
        guard observation != nil, abs(volume - baseline) > 0.03 else { return }
        let press: VolumePress = volume > baseline ? .up : .down
        pressed(press)
        // Set once, after the press: it may have changed the level.
        baseline = level?() ?? baseline
        setVolume(baseline)
    }

    private func pressed(_ press: VolumePress) {
        // Holding the button repeats.
        let now = Date()
        defer { lastPress = now }
        guard now.timeIntervalSince(lastPress) > shortestGap else { return }
        onPress(press)
    }

    private func setVolume(_ value: Float) {
        volumeView.subviews.compactMap { $0 as? UISlider }.first?.value = value
    }
}
