import UIKit
import Combine

/// Minimal MJPEG-over-HTTP reader. Accumulates bytes and emits a UIImage
/// for every complete JPEG (SOI 0xFFD8 … EOI 0xFFD9) it finds in the stream.
final class MJPEGStream: NSObject, ObservableObject, URLSessionDataDelegate {

    @Published var image: UIImage?
    @Published var isConnected = false
    @Published var lastError: String?

    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var buffer = Data()
    private let soi = Data([0xFF, 0xD8])
    private let eoi = Data([0xFF, 0xD9])

    func start(urlString: String) {
        stop()
        guard let url = URL(string: urlString) else {
            DispatchQueue.main.async { self.lastError = "Invalid pen URL" }
            return
        }
        buffer.removeAll(keepingCapacity: true)
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        let t = s.dataTask(with: URLRequest(url: url))
        task = t
        t.resume()
    }

    func stop() {
        task?.cancel(); task = nil
        session?.invalidateAndCancel(); session = nil
        DispatchQueue.main.async { self.isConnected = false }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        while let startR = buffer.firstRange(of: soi) {
            let afterSOI = buffer.index(startR.lowerBound, offsetBy: 2,
                                        limitedBy: buffer.endIndex) ?? buffer.endIndex
            guard let endR = buffer.range(of: eoi, in: afterSOI..<buffer.endIndex) else { break }
            let frame = buffer.subdata(in: startR.lowerBound..<endR.upperBound)
            buffer.removeSubrange(buffer.startIndex..<endR.upperBound)
            if let img = UIImage(data: frame) {
                DispatchQueue.main.async {
                    self.image = img
                    self.isConnected = true
                }
            }
        }
        if buffer.count > 4_000_000 { buffer.removeAll(keepingCapacity: true) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error, (error as NSError).code != NSURLErrorCancelled {
            DispatchQueue.main.async {
                self.lastError = error.localizedDescription
                self.isConnected = false
            }
        }
    }
}
