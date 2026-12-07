import Foundation

/// All the knobs you touch live here. No settings UI on purpose.
enum Config {

    /// The pen's live video URL, found during recon (nmap / browser).
    /// Most of these cheap cams expose MJPEG over HTTP, e.g.:
    ///   "http://192.168.1.1/video.mjpg"
    ///   "http://192.168.1.1:8080/?action=stream"
    /// If recon shows RTSP instead, we swap the video layer (see README).
    static let defaultStreamURL = "http://192.168.1.1/video.mjpg"

    /// Anthropic endpoint. For a first personal build the key sits here.
    /// Later: point baseURL at your Cloudflare Worker and clear the key.
    static let anthropicBaseURL = "https://api.anthropic.com/v1/messages"
    static let anthropicAPIKey  = ""   // <-- paste your sk-ant-... key

    /// Vision model. "claude-haiku-5-5" is faster & cheaper for plain OCR.
    static let model = "claude-sonnet-5-5"
}
