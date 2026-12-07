import UIKit

/// Sends a single frame to Claude with NO system prompt and no text
/// instruction. Claude simply answers about the picture.
struct ClaudeClient {

    enum ClientError: LocalizedError {
        case missingKey
        case badResponse(String)
        case noText
        var errorDescription: String? {
            switch self {
            case .missingKey:        return "Set your API key in Config.swift"
            case .badResponse(let s): return s
            case .noText:            return "Empty response from Claude"
            }
        }
    }

    static func analyze(image: UIImage) async throws -> String {
        guard !Config.anthropicAPIKey.isEmpty else { throw ClientError.missingKey }
        guard let jpeg = image.downscaled(maxEdge: 1024)
            .jpegData(compressionQuality: 0.7) else {
            throw ClientError.badResponse("Could not encode image")
        }

        var req = URLRequest(url: URL(string: Config.anthropicBaseURL)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue(Config.anthropicAPIKey, forHTTPHeaderField: "x-api-key")

        // Image-only user turn. No system prompt, no instruction text.
        let body: [String: Any] = [
            "model": Config.model,
            "max_tokens": 1024,
            "messages": [[
                "role": "user",
                "content": [[
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": "image/jpeg",
                        "data": jpeg.base64EncodedString()
                    ]
                ]]
            ]]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw ClientError.badResponse(String(data: data, encoding: .utf8) ?? "HTTP error")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]] else {
            throw ClientError.noText
        }
        let text = content.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw ClientError.noText }
        return text
    }
}

extension UIImage {
    /// Shrinks the long edge to keep uploads small & fast over 4G.
    func downscaled(maxEdge: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxEdge else { return self }
        let scale = maxEdge / longest
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        return UIGraphicsImageRenderer(size: newSize).image { _ in
            self.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
