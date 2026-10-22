import Foundation

/// The external tools the engine drives.
public struct Toolchain: Sendable, Equatable {
    public var ytDlp: URL
    public var ffmpeg: URL?

    public init(ytDlp: URL, ffmpeg: URL?) {
        self.ytDlp = ytDlp
        self.ffmpeg = ffmpeg
    }

    /// Looks in the app bundle first, then the Homebrew prefixes. $PATH is deliberately
    /// ignored so a modified environment can't substitute a different binary.
    public static func locate(bundle: Bundle = .main) -> Toolchain? {
        var directories: [URL] = []
        if let resources = bundle.resourceURL {
            directories.append(resources.appending(path: "bin", directoryHint: .isDirectory))
        }
        directories += ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(filePath: $0, directoryHint: .isDirectory) }

        func find(_ name: String) -> URL? {
            directories
                .map { $0.appending(path: name) }
                .first { FileManager.default.isExecutableFile(atPath: $0.path(percentEncoded: false)) }
        }
        guard let ytDlp = find("yt-dlp") else { return nil }
        return Toolchain(ytDlp: ytDlp, ffmpeg: find("ffmpeg"))
    }

    /// Minimal environment for child processes: nothing inherited except what the tools need.
    public var environment: [String: String] {
        let toolDirectory = ytDlp.deletingLastPathComponent().path(percentEncoded: false)
        return [
            "PATH": [toolDirectory, "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":"),
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false),
            "TMPDIR": AppPaths.temporaryDirectory.path(percentEncoded: false),
            "LANG": "en_US.UTF-8",
            "PYTHONIOENCODING": "utf-8",
        ]
    }
}
