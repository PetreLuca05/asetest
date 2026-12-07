import SwiftUI

/// Renders the live pen feed (or a connecting placeholder).
struct MJPEGView: View {
    @ObservedObject var stream: MJPEGStream

    var body: some View {
        ZStack {
            Color.black
            if let img = stream.image {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
            } else {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text(stream.isConnected ? "Waiting for frames…" : "Connecting to pen…")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                    if let err = stream.lastError {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red.opacity(0.8))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                }
            }
        }
    }
}
