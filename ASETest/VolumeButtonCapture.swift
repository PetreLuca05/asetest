import SwiftUI
import AVKit

/// Turns a hardware volume-button press into a capture trigger using
/// Apple's official AVCaptureEventInteraction (iOS 17.2+).
/// Only fires while the app is foreground with the screen on.
struct VolumeButtonCapture: UIViewControllerRepresentable {
    var onPress: () -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController()
        vc.view.backgroundColor = .clear
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction { event in
                if event.phase == .ended { onPress() }
            }
            vc.view.addInteraction(interaction)
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
