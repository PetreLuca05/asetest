import AVFoundation
import Combine

/// Zoom, focus, exposure and torch for the phone camera. Separate from
/// PhoneCamera so the controls don't redraw with every video frame.
/// Use on the main thread. Published device values come from KVO, so they also
/// follow changes made with the hardware Camera Control.
final class CameraControls: ObservableObject {

    struct Lens: Identifiable, Equatable {
        let display: CGFloat   // what the user sees: 0.5, 1, 2, 4
        let factor: CGFloat    // the device's videoZoomFactor
        var id: CGFloat { factor }
    }

    @Published private(set) var lenses: [Lens] = []
    @Published private(set) var zoom: CGFloat = 1            // videoZoomFactor
    @Published private(set) var exposureBias: Float = 0
    @Published private(set) var hasTorch = false
    @Published private(set) var isTorchOn = false
    /// Where the user tapped, 0...1 in the portrait picture. nil = automatic.
    @Published private(set) var focusPoint: CGPoint?
    @Published private(set) var focusID = UUID()             // new for every tap
    @Published private(set) var isLocked = false

    private var device: AVCaptureDevice?
    private var multiplier: CGFloat = 1
    private var observers: [NSKeyValueObservation] = []
    private var subjectObserver: AnyCancellable?

    var displayZoom: CGFloat { zoom * multiplier }
    var selectedLens: Lens? { lenses.last { $0.factor <= zoom + 0.01 } ?? lenses.first }

    /// Turns videoZoomFactor into the familiar number: on phones with an
    /// ultra-wide, factor 1 is "0.5x".
    static func displayMultiplier(for device: AVCaptureDevice) -> CGFloat {
        if #available(iOS 18.0, *) { return device.displayVideoZoomFactorMultiplier }
        guard device.constituentDevices.first?.deviceType == .builtInUltraWideCamera,
              let wide = device.virtualDeviceSwitchOverVideoZoomFactors.first else { return 1 }
        return 1 / CGFloat(truncating: wide)
    }

    func attach(_ device: AVCaptureDevice) {
        self.device = device
        multiplier = Self.displayMultiplier(for: device)
        hasTorch = device.hasTorch

        // Real lenses, plus the 2x crop the Camera app also offers.
        let factors = [device.minAvailableVideoZoomFactor]
            + device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
            + [2 / multiplier]
        lenses = factors.sorted().reduce(into: []) { result, factor in
            guard factor <= device.maxAvailableVideoZoomFactor,
                  factor - (result.last?.factor ?? 0) > 0.05 else { return }
            result.append(Lens(display: factor * multiplier, factor: factor))
        }

        observers = [
            device.observe(\.videoZoomFactor, options: [.initial, .new]) { [weak self] d, _ in
                let value = d.videoZoomFactor
                DispatchQueue.main.async { self?.zoom = value }
            },
            device.observe(\.exposureTargetBias, options: [.initial, .new]) { [weak self] d, _ in
                let value = d.exposureTargetBias
                DispatchQueue.main.async { self?.exposureBias = value }
            },
            device.observe(\.isTorchActive, options: [.initial, .new]) { [weak self] d, _ in
                let value = d.isTorchActive
                DispatchQueue.main.async { self?.isTorchOn = value }
            },
        ]
        // Like the Camera app: go back to automatic when the scene changes.
        subjectObserver = NotificationCenter.default
            .publisher(for: AVCaptureDevice.subjectAreaDidChangeNotification, object: device)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !self.isLocked else { return }
                self.resetFocus()
            }
    }

    // MARK: Zoom

    func select(_ lens: Lens) {
        if focusPoint != nil { resetFocus() }
        configure { $0.ramp(toVideoZoomFactor: lens.factor, withRate: 8) }
    }

    func setZoom(_ factor: CGFloat) {
        configure { d in
            let top = min(d.maxAvailableVideoZoomFactor, 15 / multiplier)
            d.videoZoomFactor = max(d.minAvailableVideoZoomFactor, min(factor, top))
        }
    }

    // MARK: Focus & exposure

    func focus(at point: CGPoint, lock: Bool) {
        let id = UUID()
        focusID = id
        focusPoint = point
        isLocked = lock
        // Focus points use the sensor's landscape axes; the picture is portrait.
        let sensorPoint = CGPoint(x: point.y, y: 1 - point.x)
        configure { d in
            aim(d, at: sensorPoint, focusMode: .autoFocus)   // focuses once, then holds
            d.isSubjectAreaChangeMonitoringEnabled = !lock
        }
        guard lock else { return }
        // Let exposure settle on the new point before freezing it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.isLocked, self.focusID == id else { return }
            self.configure { d in
                if d.isExposureModeSupported(.locked) { d.exposureMode = .locked }
            }
        }
    }

    func resetFocus() {
        focusPoint = nil
        isLocked = false
        configure { d in
            aim(d, at: CGPoint(x: 0.5, y: 0.5), focusMode: .continuousAutoFocus)
            d.isSubjectAreaChangeMonitoringEnabled = false
        }
    }

    func setExposureBias(_ bias: Float) {
        configure { d in
            let low = max(d.minExposureTargetBias, -3), high = min(d.maxExposureTargetBias, 3)
            d.setExposureTargetBias(max(low, min(bias, high)))
        }
    }

    private func aim(_ d: AVCaptureDevice, at point: CGPoint, focusMode: AVCaptureDevice.FocusMode) {
        if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = point }
        if d.isFocusModeSupported(focusMode) { d.focusMode = focusMode }
        if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = point }
        if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
        d.setExposureTargetBias(0)
    }

    // MARK: Torch

    func toggleTorch() {
        configure { d in
            let mode: AVCaptureDevice.TorchMode = d.isTorchActive ? .off : .on
            if d.isTorchAvailable, d.isTorchModeSupported(mode) { d.torchMode = mode }
        }
    }

    private func configure(_ change: (AVCaptureDevice) -> Void) {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        change(device)
        device.unlockForConfiguration()
    }
}
