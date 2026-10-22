import Foundation

/// Writes per-download request headers (cookies included) to a 0600 yt-dlp config file rather
/// than the command line, where any local process could read them with `ps`.
public enum HeaderConfig {
    public static func write(_ headers: [String: String], in directory: URL) throws -> URL? {
        guard !headers.isEmpty else { return nil }
        let lines = headers
            .sorted { $0.key < $1.key }
            .map { "--add-header \(quote("\($0.key):\($0.value)"))" }
        let url = directory.appending(path: "headers-\(UUID().uuidString).conf")
        let created = FileManager.default.createFile(
            atPath: url.path(percentEncoded: false),
            contents: Data((lines.joined(separator: "\n") + "\n").utf8),
            attributes: [.posixPermissions: 0o600]
        )
        guard created else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    /// POSIX single quoting, which yt-dlp's shlex-based config parser understands. Inside
    /// quotes, characters like # and " lose any special meaning.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'"'"'"#) + "'"
    }
}
