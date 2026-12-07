import SwiftUI

/// Phone camera picture: tap to focus, hold to lock, drag for exposure, pinch to zoom.
struct PhoneCameraView: View {
    @ObservedObject var camera: PhoneCamera

    var body: some View {
        ZStack {
            Color.black
            if let img = camera.image {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .overlay(CameraGestures(controls: camera.controls))
                    .overlay(FocusReticle(controls: camera.controls).allowsHitTesting(false))
            } else if let err = camera.lastError {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            } else {
                ProgressView().tint(.white)
            }
        }
    }
}

/// Lens buttons and torch, styled like the Camera app.
struct PhoneCameraControls: View {
    @ObservedObject var controls: CameraControls

    var body: some View {
        HStack(spacing: 4) {
            ForEach(controls.lenses) { lens in
                let selected = lens == controls.selectedLens
                Button { controls.select(lens) } label: {
                    Text(selected ? "\(format(controls.displayZoom))×" : format(lens.display))
                        .font(.system(size: selected ? 14 : 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(selected ? .yellow : .white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(selected ? 0.6 : 0.3), in: Circle())
                }
                .accessibilityLabel("\(format(lens.display))× lens")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if controls.hasTorch {
                Button(action: controls.toggleTorch) {
                    Image(systemName: controls.isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        .foregroundStyle(controls.isTorchOn ? .yellow : .white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.3), in: Circle())
                }
                .padding(.leading, 8)
                .accessibilityLabel(controls.isTorchOn ? "Turn torch off" : "Turn torch on")
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: Capsule())
        .sensoryFeedback(.selection, trigger: controls.selectedLens?.id)
    }

    private func format(_ value: CGFloat) -> String {
        Double(value).formatted(.number.precision(.fractionLength(0...1)))
    }
}

private struct FocusReticle: View {
    @ObservedObject var controls: CameraControls
    @State private var dimmed = false

    var body: some View {
        GeometryReader { geo in
            if let point = controls.focusPoint {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(.yellow, lineWidth: 1.5)
                    .frame(width: 76, height: 76)
                    .overlay {
                        // Sits on whichever side has room; moves with exposure.
                        Image(systemName: "sun.max.fill")
                            .foregroundStyle(.yellow)
                            .offset(x: point.x > 0.75 ? -56 : 56,
                                    y: CGFloat(-controls.exposureBias) * 20)
                    }
                    .position(x: point.x * geo.size.width, y: point.y * geo.size.height)
                    .opacity(dimmed ? 0.4 : 1)
            }
            if controls.isLocked {
                Text("AE/AF LOCK")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.yellow, in: RoundedRectangle(cornerRadius: 4))
                    .position(x: geo.size.width / 2, y: geo.size.height * 0.15)
            }
        }
        .animation(.easeOut(duration: 0.2), value: dimmed)
        .sensoryFeedback(trigger: controls.isLocked) { _, locked in locked ? .impact : nil }
        .task(id: [AnyHashable(controls.focusID), AnyHashable(controls.exposureBias)]) {
            dimmed = false
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { dimmed = true }
        }
    }
}

/// UIKit recognizers: SwiftUI's long press doesn't report where it happened.
private struct CameraGestures: UIViewRepresentable {
    let controls: CameraControls

    func makeCoordinator() -> Coordinator { Coordinator(controls: controls) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let c = context.coordinator
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap)))
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.hold)))
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch)))
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    final class Coordinator: NSObject {
        private let controls: CameraControls
        private var startZoom: CGFloat = 1
        private var startBias: Float = 0

        init(controls: CameraControls) { self.controls = controls }

        @objc func tap(_ g: UITapGestureRecognizer) { focus(g, lock: false) }

        @objc func hold(_ g: UILongPressGestureRecognizer) {
            if g.state == .began { focus(g, lock: true) }
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            if g.state == .began { startZoom = controls.zoom }
            if g.state == .changed { controls.setZoom(startZoom * g.scale) }
        }

        /// Drag up/down after tapping to brighten or darken.
        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard controls.focusPoint != nil else { return }
            if g.state == .began { startBias = controls.exposureBias }
            if g.state == .changed {
                controls.setExposureBias(startBias - Float(g.translation(in: g.view).y / 120))
            }
        }

        private func focus(_ g: UIGestureRecognizer, lock: Bool) {
            guard let view = g.view, view.bounds.width > 0, view.bounds.height > 0 else { return }
            let p = g.location(in: view)
            controls.focus(at: CGPoint(x: min(max(p.x / view.bounds.width, 0), 1),
                                       y: min(max(p.y / view.bounds.height, 0), 1)), lock: lock)
        }
    }
}
