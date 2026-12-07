import Foundation

/// All the knobs you touch live here. No settings UI on purpose.
enum Config {

    /// The pen's live video URL, found during recon (nmap / browser).
    /// Most of these cheap cams expose MJPEG over HTTP, e.g.:
    ///   "http://192.168.1.1/video.mjpg"
    ///   "http://192.168.1.1:8080/?action=stream"
    /// If recon shows RTSP instead, we swap the video layer (see README).
    static let defaultStreamURL = "http://192.168.1.1/video.mjpg"

    /// The app's server (supabase/functions/check). It holds the Claude key and the
    /// course material; the app only has a token, kept in the Keychain.
    static let serverURL = URL(string: "https://nltuajbkxxyinepzotwi.supabase.co/functions/v1/check")!
}
