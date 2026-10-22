import Foundation

public enum ValidationError: Error, Equatable, CustomStringConvertible {
    case tooLarge
    case malformed
    case unsupportedVersion(Int)
    case invalidField(String)

    public var description: String {
        switch self {
        case .tooLarge: "message exceeds \(BridgeProtocol.maxMessageBytes) bytes"
        case .malformed: "message is not a valid request"
        case .unsupportedVersion(let v): "unsupported protocol version \(v)"
        case .invalidField(let name): "invalid field: \(name)"
        }
    }
}

/// Validates everything that crosses the browser boundary. The host runs this before relaying
/// and the app runs it again before acting, so neither side trusts the other blindly.
public enum RequestValidator {
    public static let maxURLLength = 8_192
    public static let maxTitleLength = 300
    public static let maxHeaderValueLength = 16_384
    public static let maxFormatLength = 200
    public static let maxJobIds = 20
    /// Headers the extension may forward for a single download. Anything else is dropped.
    public static let allowedHeaders: Set<String> = ["cookie", "referer", "user-agent", "origin"]

    private static let idCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
    // yt-dlp format selector grammar: ids, filters like [height<=1080][ext=m4a], +, /, *.
    private static let formatCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*[]<>=^$~!?+/.,:_-")

    public static func decode(_ data: Data) throws -> BridgeRequest {
        guard data.count <= BridgeProtocol.maxMessageBytes else { throw ValidationError.tooLarge }
        let request: BridgeRequest
        do {
            request = try JSONDecoder().decode(BridgeRequest.self, from: data)
        } catch {
            throw ValidationError.malformed
        }
        return try sanitized(request)
    }

    public static func sanitized(_ request: BridgeRequest) throws -> BridgeRequest {
        guard request.v == BridgeProtocol.version else { throw ValidationError.unsupportedVersion(request.v) }
        guard isValidID(request.id) else { throw ValidationError.invalidField("id") }

        var out = BridgeRequest(id: request.id, type: request.type)
        switch request.type {
        case .ping:
            return out
        case .jobs:
            guard let ids = request.jobIds, (1...maxJobIds).contains(ids.count),
                  ids.allSatisfy({ UUID(uuidString: $0) != nil })
            else { throw ValidationError.invalidField("jobIds") }
            out.jobIds = ids
            return out
        case .probe, .enqueue:
            guard let media = request.media else { throw ValidationError.invalidField("media") }
            out.media = try sanitized(media)
        }
        if let format = request.format {
            guard isValidFormat(format) else { throw ValidationError.invalidField("format") }
            out.format = format
        }
        if let title = request.title.map(cleanTitle), !title.isEmpty {
            out.title = title
        }
        if request.type == .enqueue {
            out.destination = request.destination
        }
        return out
    }

    /// Returns the URL only if it is an absolute http(s) URL with a host and a sane length.
    public static func webURL(_ string: String) -> URL? {
        guard string.utf8.count <= maxURLLength,
              let components = URLComponents(string: string),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              let url = components.url
        else { return nil }
        return url
    }

    public static func isValidID(_ id: String) -> Bool {
        (1...64).contains(id.count) && id.unicodeScalars.allSatisfy(idCharacters.contains)
    }

    public static func isValidFormat(_ format: String) -> Bool {
        (1...maxFormatLength).contains(format.count) && format.unicodeScalars.allSatisfy(formatCharacters.contains)
    }

    static func sanitized(_ media: MediaRef) throws -> MediaRef {
        guard webURL(media.url) != nil else { throw ValidationError.invalidField("media.url") }
        var out = MediaRef(url: media.url)
        if let page = media.pageUrl, webURL(page) != nil {
            out.pageUrl = page
        }
        var kept: [String: String] = [:]
        for (name, value) in media.headers ?? [:] {
            let key = name.lowercased()
            guard allowedHeaders.contains(key), isSafeHeaderValue(value) else { continue }
            kept[key] = value
        }
        out.headers = kept.isEmpty ? nil : kept
        return out
    }

    /// Rejects control characters so a value can never smuggle in extra header lines.
    static func isSafeHeaderValue(_ value: String) -> Bool {
        value.utf8.count <= maxHeaderValueLength
            && value.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
    }

    public static func cleanTitle(_ title: String) -> String {
        let visible = title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(visible))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(maxTitleLength)
            .description
    }
}
