import Foundation

/// Builds yt-dlp argument vectors. Processes are always started with an explicit argument
/// array (never a shell), and the URL always follows "--" so it can't be read as an option.
public enum YtDlpArguments {
    public static let defaultFormat = "bv*+ba/b"
    public static let defaultOutputTemplate = FilenameStyle.titleAndID.template

    static let progressTemplate = [
        "download:VG|%(progress.status)s",
        "%(progress.downloaded_bytes)s",
        "%(progress.total_bytes)s",
        "%(progress.total_bytes_estimate)s",
        "%(progress.speed)s",
        "%(progress.eta)s",
        "%(progress.fragment_index)s",
        "%(progress.fragment_count)s",
    ].joined(separator: "|")
    static let postprocessTemplate = "postprocess:VGPP|%(progress.status)s|%(progress.postprocessor)s"

    /// Options every invocation shares. --ignore-config stops user and system yt-dlp config
    /// files from changing behaviour; the only config read is our own header file.
    static func common(headerConfig: URL?, jsRuntime: URL?) -> [String] {
        var args = ["--ignore-config", "--no-playlist", "--color", "never"]
        if let headerConfig {
            args += ["--config-locations", headerConfig.path(percentEncoded: false)]
        }
        // Point yt-dlp at the exact Deno to use instead of searching $PATH.
        if let jsRuntime {
            args += ["--js-runtimes", "deno:" + jsRuntime.path(percentEncoded: false)]
        }
        return args
    }

    public static func download(
        url: URL,
        format: String?,
        directory: URL,
        ffmpeg: URL?,
        headerConfig: URL?,
        outputTemplate: String = defaultOutputTemplate,
        rateLimit: Int64? = nil,
        jsRuntime: URL? = nil,
        title: String? = nil
    ) -> [String] {
        var args = common(headerConfig: headerConfig, jsRuntime: jsRuntime)
        args += [
            "--newline", "--progress",
            "--progress-template", progressTemplate,
            "--progress-template", postprocessTemplate,
            "--print", "before_dl:VGTITLE|%(title)s",
            "--print", "before_dl:VGNAME|%(filename)s",
            "--print", "after_move:VGFILE|%(filepath)s",
            "--no-simulate",
            "--paths", directory.path(percentEncoded: false),
            "--output", outputTemplate,
            "--format", format ?? defaultFormat,
            "--merge-output-format", "mp4",
            "--concurrent-fragments", "8",
            "--retries", "10",
            "--fragment-retries", "10",
            "--continue",
            "--no-mtime",
        ]
        if let ffmpeg {
            args += ["--ffmpeg-location", ffmpeg.path(percentEncoded: false)]
        }
        if let rateLimit, rateLimit > 0 {
            args += ["--limit-rate", String(rateLimit)]
        }
        args += placeholderNaming(url: url, title: title)
        return args + ["--", url.absoluteString]
    }

    /// yt-dlp's generic extractor names a bare media URL after its file, so every HLS stream is
    /// titled "master" with id "master" and all of them write to "master [master].mp4"; the
    /// second one is then skipped as "already downloaded". When the extracted title/id are just
    /// that file name, swap in the page title and a hash of the URL. Real extractors are untouched.
    static func placeholderNaming(url: URL, title: String?) -> [String] {
        let stem = DirectMedia.fileStem(of: url)
        guard !stem.isEmpty else { return [] }
        let pattern = pythonRegexEscape(stem)
        var args: [String] = []
        if let title, !DirectMedia.isPlaceholderTitle(title, for: url) {
            args += ["--replace-in-metadata", "title", "(?is)^\(pattern)$", pythonReplacementEscape(title)]
        }
        // The generic id is taken from the raw URL, so it can carry the query string too.
        args += ["--replace-in-metadata", "id", "(?is)^\(pattern)([.?].*)?$", DirectMedia.urlHash(url)]
        return args
    }

    /// Escapes everything but ASCII letters, digits and "_" so Python's `re` reads it literally.
    static func pythonRegexEscape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            let plain = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_")
            if !plain { out.append("\\") }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    /// In a Python `re.sub` replacement only the backslash is special.
    static func pythonReplacementEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
    }

    /// An output template that produces exactly `name`: yt-dlp's "%" escaped, and path
    /// separators replaced so the name can't point outside the download folder.
    public static func literalTemplate(_ name: String) -> String {
        var safe = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        safe = safe.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if safe.isEmpty { safe = "video" }
        let escaped = safe.replacingOccurrences(of: "%", with: "%%")
        // Only a short alphanumeric suffix counts as an extension; otherwise let yt-dlp add one.
        let ext = (safe as NSString).pathExtension
        let hasExtension = (1...5).contains(ext.count) && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return hasExtension ? escaped : escaped + ".%(ext)s"
    }

    public static func probe(url: URL, headerConfig: URL?, jsRuntime: URL? = nil) -> [String] {
        common(headerConfig: headerConfig, jsRuntime: jsRuntime) + ["--dump-single-json", "--skip-download", "--", url.absoluteString]
    }
}
