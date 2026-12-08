import SwiftUI
import AVKit
import MediaPlayer

enum VolumePress { case up, down }

/// Tells presses from other volume changes. Compares with the volume before, not with the
/// one it should have: the reset can be late, or several presses can come before it.
struct VolumeTracker {
    /// Same button again sooner than this is the button being held.
    var shortestGap = 0.5
    /// Whether the other button also has to wait.
    var bothWait = true
    var last: Float = 0.5
    var target: Float = 0.5
    private var resetUntil = Date.distantPast
    private var lastPress: (press: VolumePress, time: Date)?

    mutating func willReset(at time: Date) { resetUntil = time.addingTimeInterval(0.5) }

    mutating func changed(to volume: Float, at time: Date) -> VolumePress? {
        let step = volume - last
        last = volume
        if time < resetUntil, abs(volume - target) < 0.02 {
            resetUntil = .distantPast
            return nil
        }
        // A press moves 1/16. Anything bigger is a slider or other headphones.
        guard (0.02...0.1).contains(abs(step)) else { return nil }
        return accept(step > 0 ? .up : .down, at: time)
    }

    mutating func accept(_ press: VolumePress, at time: Date) -> VolumePress? {
        defer { lastPress = (press, time) }
        if let lastPress, bothWait || lastPress.press == press,
           time.timeIntervalSince(lastPress.time) < shortestGap { return nil }
        return press
    }
}

/// Passes on presses of the volume buttons, two ways:
///  1. AVCaptureEventInteraction (iOS 17.2+), which also covers Camera Control: its
///     click arrives as `down`. iOS only delivers it while the iPhone's own camera is
///     running.
///  2. Watching the system volume, for the pen and the answers. Presses are undone a
///     moment later, so the volume stays put and never hits an end stop.
/// When 1 handles a press the volume doesn't move, so 2 stays quiet.
/// Only works while the app is foreground with the screen on.
struct VolumeButtons: UIViewControllerRepresentable {
    /// The volume to keep, if not the one the user had. Asked again after every press.
    var level: (() -> Float)?
    /// The same value, so a change made on screen gets here.
    var shownLevel: Float?
    /// For stepping through something: quick presses all count.
    var isQuick = false
    var onPress: (VolumePress) -> Void

    func makeUIViewController(context: Context) -> VolumeButtonController {
        let vc = VolumeButtonController()
        updateUIViewController(vc, context: context)
        return vc
    }

    func updateUIViewController(_ vc: VolumeButtonController, context: Context) {
        vc.onPress = onPress
        vc.level = level
        vc.tracker.shortestGap = isQuick ? 0.15 : 0.5
        vc.tracker.bothWait = !isQuick
        vc.applyLevel()
    }
}

final class VolumeButtonController: UIViewController {
    var onPress: (VolumePress) -> Void = { _ in }
    var level: (() -> Float)?
    var tracker = VolumeTracker()

    // Having an MPVolumeView on screen hides the system volume HUD, and its
    // slider is the only way to set the volume. Parked out of sight.
    private let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 100, height: 40))
    private var observation: NSKeyValueObservation?
    private var isVisible = false
    private var originalVolume: Float = 0.5
    private var reset: DispatchWorkItem?
    private var interaction: (any UIInteraction)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(volumeView)
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction(
                primary: { [weak self] in if $0.phase == .ended { self?.pressed(.down, at: Date()) } },
                secondary: { [weak self] in if $0.phase == .ended { self?.pressed(.up, at: Date()) } })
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

    /// Follows a volume that was changed on screen.
    func applyLevel() {
        guard observation != nil, let wanted = level?(), abs(wanted - tracker.target) > 0.001 else { return }
        tracker.target = wanted
        resetVolume(after: 0)
    }

    @objc private func startWatching() {
        guard isVisible, observation == nil,
              UIApplication.shared.applicationState == .active else { return }
        AudioSession.activate()
        let audio = AVAudioSession.sharedInstance()
        originalVolume = audio.outputVolume
        tracker.last = originalVolume
        // Leave room for presses in either direction.
        tracker.target = level?() ?? (min(max(originalVolume, 0.125), 0.875) * 16).rounded() / 16
        observation = audio.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let volume = change.newValue else { return }
            // Timed here: if the app is busy, two presses get through at the same moment.
            let time = Date()
            DispatchQueue.main.async { self?.volumeChanged(to: volume, at: time) }
        }
        // MPVolumeView needs a moment on screen before its slider works.
        resetVolume(after: 0.3)
    }

    @objc private func stopWatching() {
        guard observation != nil else { return }
        observation = nil
        reset?.cancel()
        if tracker.last != originalVolume || tracker.target != originalVolume { setVolume(originalVolume) }
    }

    private func volumeChanged(to volume: Float, at time: Date) {
        guard observation != nil else { return }
        let press = tracker.changed(to: volume, at: time)
        if let press { onPress(press) }
        // After the last of several quick presses, unless the volume is about to run out.
        if abs(volume - tracker.target) > 0.01 { resetVolume(after: volume < 0.07 || volume > 0.93 ? 0 : 0.25) }
    }

    private func pressed(_ press: VolumePress, at time: Date) {
        if let press = tracker.accept(press, at: time) { onPress(press) }
    }

    private func resetVolume(after seconds: Double) {
        reset?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, observation != nil, abs(tracker.last - tracker.target) > 0.01 else { return }
            tracker.willReset(at: Date())
            setVolume(tracker.target)
        }
        reset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func setVolume(_ value: Float) {
        volumeView.subviews.compactMap { $0 as? UISlider }.first?.value = value
    }
}
