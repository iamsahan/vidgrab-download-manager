import Foundation
import VidGrabProtocol

public enum AppPaths {
    public static var stateFile: URL {
        SharedPaths.supportDirectory.appending(path: "downloads.json")
    }

    /// Private scratch space (0700) for short-lived files such as per-download header configs.
    public static var temporaryDirectory: URL {
        SharedPaths.supportDirectory.appending(path: "tmp", directoryHint: .isDirectory)
    }

    /// yt-dlp kept up to date by VidGrab (0700).
    public static var toolsDirectory: URL {
        SharedPaths.supportDirectory.appending(path: "bin", directoryHint: .isDirectory)
    }

    public static var defaultDownloadDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads", directoryHint: .isDirectory)
    }

    /// Creates the support directories and removes scratch files a crash may have left behind,
    /// since those can contain cookies.
    public static func prepare() throws {
        let fm = FileManager.default
        try SharedPaths.ensureSupportDirectory()
        try fm.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temporaryDirectory.path(percentEncoded: false))
        for file in (try? fm.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: file)
        }
    }
}
