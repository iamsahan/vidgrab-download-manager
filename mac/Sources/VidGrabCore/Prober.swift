import Foundation
import VidGrabProtocol

public enum ProbeError: Error, Equatable {
    case drmProtected
    case unreadable
    case failed(String)
}

/// Asks yt-dlp what a URL offers, without downloading anything.
public struct Prober: Sendable {
    public var toolchain: Toolchain
    public var timeout: Duration = .seconds(45)

    public init(toolchain: Toolchain) {
        self.toolchain = toolchain
    }

    public func probe(url: URL, headers: [String: String]) async throws -> ProbeResult {
        let config = try HeaderConfig.write(headers, in: AppPaths.temporaryDirectory)
        defer {
            if let config { try? FileManager.default.removeItem(at: config) }
        }
        let process = ToolProcess(
            executable: toolchain.ytDlp,
            arguments: YtDlpArguments.probe(url: url, headerConfig: config, jsRuntime: toolchain.deno),
            environment: toolchain.environment,
            workingDirectory: AppPaths.temporaryDirectory
        )
        let lines = try process.start()
        let deadline = Task { [timeout] in
            try await Task.sleep(for: timeout)
            process.stop(gracePeriod: 1)
        }
        defer { deadline.cancel() }

        var json: String?
        var lastError: String?
        for await line in lines {
            if line.hasPrefix("{") {
                json = line
            } else if case .error(let message) = OutputParser.parse(line) {
                lastError = message
            }
        }
        let status = await process.waitForExit()

        if let lastError, lastError.localizedCaseInsensitiveContains("DRM") {
            throw ProbeError.drmProtected
        }
        guard status == 0, let json else {
            throw ProbeError.failed(lastError ?? "yt-dlp exited with status \(status)")
        }
        return try ProbeParser.parse(Data(json.utf8))
    }
}

/// Turns yt-dlp's info JSON into a short, user-facing list of qualities.
public enum ProbeParser {
    struct Format {
        var id: String
        var ext: String
        var height: Int?
        var vcodec: String?
        var acodec: String?
        var tbr: Double
        var bytes: Int64?
        var hasDRM: Bool

        // yt-dlp reports "none" for a missing stream and omits the field when unknown.
        var hasVideo: Bool { vcodec != "none" }
        var hasAudio: Bool { acodec != "none" }
        var isAVC: Bool { vcodec?.hasPrefix("avc1") == true }

        init?(_ json: [String: Any]) {
            guard let id = json["format_id"] as? String, RequestValidator.isValidFormat(id) else { return nil }
            self.id = id
            ext = json["ext"] as? String ?? "mp4"
            height = json["height"] as? Int
            vcodec = json["vcodec"] as? String
            acodec = json["acodec"] as? String
            tbr = json["tbr"] as? Double ?? 0
            bytes = ((json["filesize"] ?? json["filesize_approx"]) as? NSNumber)?.int64Value
            hasDRM = json["has_drm"] as? Bool ?? false
        }
    }

    public static func parse(_ data: Data) throws -> ProbeResult {
        guard var info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProbeError.unreadable
        }
        if info["_type"] as? String == "playlist", let first = (info["entries"] as? [[String: Any]])?.first {
            info = first
        }

        let raw = info["formats"] as? [[String: Any]] ?? []
        let formats = raw.compactMap(Format.init)
        if !formats.isEmpty, formats.allSatisfy(\.hasDRM) {
            throw ProbeError.drmProtected
        }
        let usable = formats.filter { !$0.hasDRM && ($0.hasVideo || $0.hasAudio) }

        let bestAudio = usable
            .filter { !$0.hasVideo && $0.hasAudio }
            .max { ($0.ext == "m4a" ? 1 : 0, $0.tbr) < ($1.ext == "m4a" ? 1 : 0, $1.tbr) }

        var options: [FormatOption] = []
        let videos = usable.filter { $0.hasVideo && $0.height != nil }
        for (height, group) in Dictionary(grouping: videos, by: { $0.height ?? 0 }) {
            // Prefer H.264 at each height: it plays everywhere, including QuickTime.
            guard let pick = group.max(by: { rank($0) < rank($1) }) else { continue }
            if pick.hasAudio {
                options.append(FormatOption(selector: pick.id, height: height, ext: "mp4", vcodec: pick.vcodec, approxBytes: pick.bytes, audioOnly: false))
            } else {
                let bytes = pick.bytes.map { $0 + (bestAudio?.bytes ?? 0) }
                options.append(FormatOption(
                    selector: "\(pick.id)+bestaudio[ext=m4a]/\(pick.id)+bestaudio",
                    height: height, ext: "mp4", vcodec: pick.vcodec, approxBytes: bytes, audioOnly: false
                ))
            }
        }
        options.sort { ($0.height ?? 0) > ($1.height ?? 0) }

        if let bestAudio {
            options.append(FormatOption(
                selector: "bestaudio[ext=m4a]/bestaudio", height: nil, ext: bestAudio.ext,
                vcodec: nil, approxBytes: bestAudio.bytes, audioOnly: true
            ))
        }
        if options.isEmpty {
            // Direct files and simple pages expose a single unnamed format.
            options.append(FormatOption(
                selector: YtDlpArguments.defaultFormat, height: info["height"] as? Int,
                ext: info["ext"] as? String ?? "mp4", vcodec: nil,
                approxBytes: (info["filesize"] as? NSNumber)?.int64Value, audioOnly: false
            ))
        }

        return ProbeResult(
            title: RequestValidator.cleanTitle(info["title"] as? String ?? "Video"),
            durationSeconds: (info["duration"] as? NSNumber)?.doubleValue,
            thumbnail: (info["thumbnail"] as? String).flatMap { RequestValidator.webURL($0)?.absoluteString },
            options: options
        )
    }

    private static func rank(_ format: Format) -> (Int, Int, Double) {
        (format.isAVC ? 1 : 0, format.hasAudio ? 1 : 0, format.tbr)
    }
}
