import CryptoKit
import Foundation

/// Helpers for bare media URLs (a stream playlist or a file served by a script), where the URL's
/// file name ("master.m3u8", "remote_control.php") says nothing about the video.
public enum DirectMedia {
    /// The URL's last path component without its extension, as yt-dlp's generic extractor
    /// derives a title: "…/hls/master.m3u8?t=1" → "master".
    public static func fileStem(of url: URL) -> String {
        (url.lastPathComponent as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "")
    }

    /// True when `title` carries no more information than the URL itself: empty, the file
    /// stem, the file name, or the host.
    public static func isPlaceholderTitle(_ title: String, for url: URL) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.isEmpty { return true }
        let stem = fileStem(of: url).lowercased()
        return (!stem.isEmpty && t == stem)
            || t == url.lastPathComponent.lowercased()
            || t == url.host()?.lowercased()
    }

    /// A short stable id for a URL, used where yt-dlp would otherwise reuse the file stem.
    public static func urlHash(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(5).map { String(format: "%02x", $0) }.joined()
    }
}
