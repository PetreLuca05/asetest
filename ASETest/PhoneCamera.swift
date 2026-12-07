import AVFoundation
import CoreImage
import UIKit

/// The iPhone's back camera, published as UIImages like MJPEGStream so both
/// sources share the same capture flow. Call start()/stop() on the main thread.
final class PhoneCamera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    @Published var image: UIImage?
    @Published var lastError: String?

    let controls = CameraControls()

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "phone-camera")
    private let ciContext = CIContext()
    private var isConfigured = false   // only touched on `queue`
    private var isActive = false       // only touched on main

    func start() {
        isActive = true
        lastError = nil
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                // The user may have switched back while the prompt was up.
                guard self.isActive else { return }
                guard granted else {
                    self.lastError = "Allow camera access in Settings → Privacy & Security → Camera"
                    return
                }
                self.queue.async { self.run() }
            }
        }
    }

    func stop() {
        isActive = false
        image = nil
        controls.resetFocus()
        queue.async { self.session.stopRunning() }
    }

    private func run() {
        if !isConfigured { isConfigured = configure() }
        guard isConfigured else {
            DispatchQueue.main.async { self.lastError = "Could not open the phone camera" }
            return
        }
        session.startRunning()
    }

    private func configure() -> Bool {
        // Prefer the multi-lens camera: iOS then switches lenses as you zoom,
        // and to the ultra-wide for close-ups. First available type wins.
        let device = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera],
            mediaType: .video, position: .back).devices.first
        guard let device,
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return false }
        let output = AVCaptureVideoDataOutput()
        guard session.canAddOutput(output) else { return false }

        session.beginConfiguration()
        session.addInput(input)
        if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
        // The app is portrait-only; the sensor is landscape.
        if let connection = output.connection(with: .video),
           connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        if #available(iOS 18.0, *) { addCameraControl(for: device) }
        session.commitConfiguration()

        // Open at 1x rather than the ultra-wide.
        if (try? device.lockForConfiguration()) != nil {
            device.videoZoomFactor = max(device.minAvailableVideoZoomFactor,
                                         1 / CameraControls.displayMultiplier(for: device))
            device.unlockForConfiguration()
        }
        DispatchQueue.main.async { self.controls.attach(device) }
        return true
    }

    /// Zoom and exposure on the hardware Camera Control (iPhone 16 and later).
    @available(iOS 18.0, *)
    private func addCameraControl(for device: AVCaptureDevice) {
        guard session.supportsControls else { return }
        session.setControlsDelegate(self, queue: queue)
        for control in [AVCaptureSystemZoomSlider(device: device),
                        AVCaptureSystemExposureBiasSlider(device: device)] as [AVCaptureControl]
        where session.canAddControl(control) {
            session.addControl(control)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ci = CIImage(cvPixelBuffer: pixels)
        guard let cg = ciContext.createCGImage(ci, from: ci.extent) else { return }
        let frame = UIImage(cgImage: cg)
        DispatchQueue.main.async {
            guard self.isActive else { return }
            self.image = frame
        }
    }
}

/// iOS only shows the Camera Control sliders when a delegate is set.
@available(iOS 18.0, *)
extension PhoneCamera: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}
