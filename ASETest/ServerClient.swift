import Security
import UIKit

/// Where a photo came from. The server answers practice tests from the gallery in
/// full, and only marks the student's own answers on camera photos.
enum PhotoOrigin: String, Codable {
    case gallery, camera
}

/// What to check against, chosen in the Memory tab.
struct CheckSettings: Equatable, Sendable {
    static let chapterKey = "chapter"
    static let cacheKey = "cache"

    var chapter: String   // empty = all chapters
    var cache: String     // "5m" or "1h"

    /// Roughly. Single chapters have 30,000 to 65,000.
    var materialTokens: Int { chapter.isEmpty ? 330_000 : 50_000 }

    static var current: CheckSettings {
        let defaults = UserDefaults.standard
        return CheckSettings(chapter: defaults.string(forKey: chapterKey) ?? "",
                             cache: defaults.string(forKey: cacheKey) ?? "5m")
    }
}

struct Chapter: Decodable, Identifiable {
    let chapter: String
    let files: Int
    let pages: Int
    var id: String { chapter }
}

/// Sends photos to the app's server and hands over the answers as they arrive.
enum ServerClient {

    struct ServerError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The longest edge the model reads at full detail.
    static let maxImageEdge: CGFloat = 2576
    /// In one check, like on the server.
    static let maxPictures = 10
    private static let maxUpload = 11_500_000

    /// Many pictures are sent smaller, so the upload stays quick.
    static func edge(for count: Int) -> CGFloat { count > 3 ? 2000 : maxImageEdge }

    static func chapters() async throws -> [Chapter] {
        let (data, response) = try await URLSession.shared.data(for: request("chapters", method: "GET"))
        try verify(response, body: data)
        return try JSONDecoder().decode([Chapter].self, from: data)
    }

    /// Loads the material into Claude's cache without answering anything.
    static func warm(_ settings: CheckSettings) async throws {
        let (data, response) = try await URLSession.shared.data(for: request("warm", settings: settings))
        try verify(response, body: data)
    }

    /// Every item arrives several times, each time more complete than before.
    static func check(_ images: [UIImage], origin: PhotoOrigin, settings: CheckSettings,
                      onItem: @MainActor (AnswerItem) -> Void) async throws {
        let photos = try encode(images)
        var req = try request("", settings: settings, origin: origin)
        let boundary = UUID().uuidString
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        for (index, photo) in photos.enumerated() {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"\(index + 1).jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            body.append(photo)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        req.httpBody = body

        // Sending the check alongside a warm-up would read, and bill, the material twice.
        await CacheWarmer.shared.wait()
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        if (response as? HTTPURLResponse)?.statusCode != 200 {
            var body = Data()
            for try await byte in bytes { body.append(byte) }
            try verify(response, body: body)
        }

        struct Event: Decodable { let type: String; let message: String? }
        var problem: String?
        var isFinished = false
        for try await line in bytes.lines where line.hasPrefix("data:") {
            let data = Data(line.dropFirst(5).utf8)
            let event = try JSONDecoder().decode(Event.self, from: data)
            switch event.type {
            case "item":  await onItem(try JSONDecoder().decode(AnswerItem.self, from: data))
            case "error": problem = event.message ?? "The server had a problem"
            case "done":  isFinished = true
            default:      break
            }
        }
        if let problem { throw ServerError(message: problem) }
        guard isFinished else {
            throw ServerError(message: "The connection dropped before the answers were finished")
        }
        await CacheWarmer.shared.markUsed(settings)
    }

    /// Smaller still if the server's limit needs it.
    private static func encode(_ images: [UIImage]) throws -> [Data] {
        for (edge, quality) in [(edge(for: images.count), 0.8), (1800, 0.6), (1500, 0.5)] {
            let photos = images.compactMap { $0.downscaled(maxEdge: edge).jpegData(compressionQuality: quality) }
            guard photos.count == images.count else { throw ServerError(message: "Could not encode a picture") }
            if photos.reduce(0, { $0 + $1.count }) <= maxUpload { return photos }
        }
        throw ServerError(message: "The pictures are too big to send together")
    }

    private static func request(_ path: String, method: String = "POST", settings: CheckSettings? = nil,
                                origin: PhotoOrigin? = nil) throws -> URLRequest {
        guard let token = AppToken.read() else {
            throw ServerError(message: "No app token on this phone. Run tools/server/app_token.py on the Mac")
        }
        var url = path.isEmpty ? Config.serverURL : Config.serverURL.appending(path: path)
        if let settings {
            url.append(queryItems: [.init(name: "chapter", value: settings.chapter),
                                    .init(name: "cache", value: settings.cache)])
        }
        if let origin { url.append(queryItems: [.init(name: "origin", value: origin.rawValue)]) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 150
        req.setValue(token, forHTTPHeaderField: "x-app-token")
        return req
    }

    private static func verify(_ response: URLResponse, body: Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status != 200 else { return }
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        throw ServerError(message: json?["error"] as? String ?? "Server error \(status)")
    }
}

/// Loads the material into Claude's cache while a photo is being picked or taken,
/// unless it is still there from a moment ago. Loading is what costs the most.
actor CacheWarmer {
    static let shared = CacheWarmer()

    private var warming: Task<Void, Never>?
    // Kept between launches, so reopening the app doesn't load again.
    private let defaults = UserDefaults.standard

    /// Only for a single chapter: loading all of them costs several times more, so
    /// that waits for a real picture.
    func warm(_ settings: CheckSettings) {
        guard !settings.chapter.isEmpty, warming == nil, !Self.isWarm(settings),
              EarlyLoads.today < EarlyLoads.dailyLimit else { return }
        EarlyLoads.add()   // before sending: a load that fails on the way back is still billed
        warming = Task {
            // If this fails, the real check reports the problem.
            if (try? await ServerClient.warm(settings)) != nil { markUsed(settings) }
            warming = nil
        }
    }

    func wait() async { await warming?.value }

    /// Whether the next check has to load the material first.
    func isCold(_ settings: CheckSettings) async -> Bool {
        await wait()
        return !Self.isWarm(settings)
    }

    func markUsed(_ settings: CheckSettings) {
        let minutes: Double = settings.cache == "1h" ? 59 : 4   // a minute's margin
        defaults.set(Date().addingTimeInterval(minutes * 60), forKey: Self.key(settings))
    }

    static func isWarm(_ settings: CheckSettings) -> Bool {
        (UserDefaults.standard.object(forKey: key(settings)) as? Date).map { $0 > Date() } ?? false
    }

    private static func key(_ settings: CheckSettings) -> String {
        "warm until|\(settings.cache)|\(settings.chapter)"
    }
}

/// Counts the loads made before there is a picture, so a pen that keeps reconnecting
/// can't run up the cost. Checks themselves are not affected.
enum EarlyLoads {
    static let dailyLimit = 15
    private static let dayKey = "early loads day"
    private static let countKey = "early loads count"

    static var today: Int {
        let defaults = UserDefaults.standard
        guard let day = defaults.object(forKey: dayKey) as? Date, Calendar.current.isDateInToday(day) else { return 0 }
        return defaults.integer(forKey: countKey)
    }

    static func add() {
        let count = today + 1
        UserDefaults.standard.set(Date(), forKey: dayKey)
        UserDefaults.standard.set(count, forKey: countKey)
    }
}

/// The secret that lets this phone use the server. tools/server/app_token.py on the
/// Mac hands it over at launch; after that it only lives in the Keychain.
enum AppToken {
    private static let item: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "app-token"
    ]

    static func saveFromLaunch() {
        guard let token = ProcessInfo.processInfo.environment["APP_TOKEN"], !token.isEmpty else { return }
        SecItemDelete(item as CFDictionary)
        var new = item
        new[kSecValueData] = Data(token.utf8)
        new[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(new as CFDictionary, nil)
        if status != errSecSuccess { print("Saving the app token failed: \(status)") }
    }

    static func read() -> String? {
        var query = item
        query[kSecReturnData] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension UIImage {
    /// Shrinks the long edge to keep uploads small & fast over 4G.
    func downscaled(maxEdge: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxEdge || imageOrientation != .up else { return self }
        let scale = min(1, maxEdge / longest)
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1   // sizes are pixels, not 3x screen points
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            self.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
