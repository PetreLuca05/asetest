import SwiftUI
import AVKit
import MediaPlayer

/// Turns a hardware volume-button press into a capture trigger, two ways:
///  1. AVCaptureEventInteraction (iOS 17.2+), which also covers Camera Control.
///     iOS only delivers it while the iPhone's own camera is running.
///  2. Watching the system volume, for the pen. Each press is undone straight
///     away, so the volume stays put and never hits an end stop.
/// When 1 handles a press the volume doesn't move, so 2 stays quiet.
/// Only works while the app is foreground with the screen on.
struct VolumeButtonCapture: UIViewControllerRepresentable {
    var onPress: () -> Void

    func makeUIViewController(context: Context) -> VolumeButtonController {
        let vc = VolumeButtonController()
        vc.onPress = onPress
        return vc
    }

    func updateUIViewController(_ vc: VolumeButtonController, context: Context) {
        vc.onPress = onPress
    }
}

final class VolumeButtonController: UIViewController {
    var onPress: () -> Void = {}

    // Having an MPVolumeView on screen hides the system volume HUD, and its
    // slider is the only way to set the volume. Parked out of sight.
    private let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 100, height: 40))
    private var observation: NSKeyValueObservation?
    private var isVisible = false
    private var originalVolume: Float = 0.5
    private var baseline: Float = 0.5
    private var lastPress = Date.distantPast

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(volumeView)
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction { [weak self] event in
                if event.phase == .ended { self?.pressed() }
            }
            interaction.isEnabled = true
            view.addInteraction(interaction)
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
        startWatching()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        stopWatching()
    }

    @objc private func startWatching() {
        guard isVisible, observation == nil,
              UIApplication.shared.applicationState == .active else { return }
        let audio = AVAudioSession.sharedInstance()
        // .ambient + mixWithOthers: don't interrupt music that's playing.
        try? audio.setCategory(.ambient, options: .mixWithOthers)
        try? audio.setActive(true)
        originalVolume = audio.outputVolume
        // Leave room for a press in either direction.
        baseline = min(max(originalVolume, 0.1), 0.9)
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
        setVolume(baseline)
        pressed()
    }

    private func pressed() {
        // Holding the button repeats; treat that as one press.
        let now = Date()
        defer { lastPress = now }
        guard now.timeIntervalSince(lastPress) > 0.5 else { return }
        onPress()
    }

    private func setVolume(_ value: Float) {
        volumeView.subviews.compactMap { $0 as? UISlider }.first?.value = value
    }
}
