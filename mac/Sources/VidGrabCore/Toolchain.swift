import Foundation

/// The external tools the engine drives.
public struct Toolchain: Sendable, Equatable {
    public var ytDlp: URL
    public var ffmpeg: URL?
    /// JavaScript runtime yt-dlp uses to solve site challenges (YouTube needs one).
    public var deno: URL?

    public init(ytDlp: URL, ffmpeg: URL?, deno: URL? = nil) {
        self.ytDlp = ytDlp
        self.ffmpeg = ffmpeg
        self.deno = deno
    }

    public static let systemDirectories = ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(filePath: $0, directoryHint: .isDirectory) }

    /// Finds the tools, in this order:
    /// 1. yt-dlp updated by VidGrab (Application Support/VidGrab/bin; checksum-verified on install),
    /// 2. the copies bundled in the app (Contents/Resources/bin),
    /// 3. Homebrew, for development builds.
    /// $PATH is deliberately ignored so a modified environment can't substitute a different binary.
    public static func locate(bundle: Bundle = .main) -> Toolchain? {
        locate(
            updates: AppPaths.toolsDirectory,
            bundled: bundle.resourceURL?.appending(path: "bin", directoryHint: .isDirectory),
            system: systemDirectories
        )
    }

    static func locate(updates: URL?, bundled: URL?, system: [URL]) -> Toolchain? {
        let shared = [bundled].compactMap { $0 } + system
        guard let ytDlp = find("yt-dlp", in: [updates].compactMap { $0 } + shared) else { return nil }
        return Toolchain(ytDlp: ytDlp, ffmpeg: find("ffmpeg", in: shared), deno: find("deno", in: shared))
    }

    private static func find(_ name: String, in directories: [URL]) -> URL? {
        directories
            .map { $0.appending(path: name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path(percentEncoded: false)) }
    }

    /// Minimal environment for child processes: nothing inherited except what the tools need.
    public var environment: [String: String] {
        var directories: [String] = []
        for tool in [ytDlp, deno, ffmpeg].compactMap({ $0 }) {
            var directory = tool.deletingLastPathComponent().path(percentEncoded: false)
            if directory.count > 1, directory.hasSuffix("/") { directory.removeLast() }
            if !directories.contains(directory) { directories.append(directory) }
        }
        return [
            "PATH": (directories + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":"),
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false),
            "TMPDIR": AppPaths.temporaryDirectory.path(percentEncoded: false),
            "LANG": "en_US.UTF-8",
            "PYTHONIOENCODING": "utf-8",
        ]
    }
}

/// Versions of the tools bundled in the app, from Resources/bin/versions.json (written by
/// scripts/fetch-tools.py from tools.lock.json).
public enum BundledTools {
    public static func versions(bundle: Bundle = .main) -> [String: String] {
        guard let url = bundle.resourceURL?.appending(path: "bin/versions.json"),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
        else { return [:] }
        return object.compactMapValues { $0["version"] as? String }
    }
}

/// Reads a tool's version by running it, e.g. `yt-dlp --version`.
public enum ToolVersion {
    public static func read(_ executable: URL, arguments: [String] = ["--version"], timeout: Duration = .seconds(60)) async -> String? {
        let process = ToolProcess(executable: executable, arguments: arguments, environment: ["PATH": "/usr/bin:/bin"])
        guard let lines = try? process.start() else { return nil }
        let deadline = Task {
            try await Task.sleep(for: timeout)
            process.stop(gracePeriod: 1)
        }
        defer { deadline.cancel() }
        var first: String?
        for await line in lines where first == nil {
            first = line.trimmingCharacters(in: .whitespaces)
        }
        guard await process.waitForExit() == 0 else { return nil }
        return first
    }
}
