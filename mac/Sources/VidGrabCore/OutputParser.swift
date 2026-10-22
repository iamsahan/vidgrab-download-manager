import Foundation

public enum OutputEvent: Equatable, Sendable {
    case progress(TransferProgress)
    case postProcessing(String)
    case title(String)
    case workingFile(String)
    case file(String)
    case error(String)
}

/// Parses the tagged lines produced by the templates in YtDlpArguments.
public enum OutputParser {
    public static func parse(_ line: String) -> OutputEvent? {
        if line.hasPrefix("VG|") {
            return parseProgress(line)
        }
        if line.hasPrefix("VGPP|") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 3, parts[1] != "finished" else { return nil }
            return .postProcessing(String(parts[2]))
        }
        if let value = value(of: "VGTITLE|", in: line) { return .title(value) }
        if let value = value(of: "VGNAME|", in: line) { return .workingFile(value) }
        if let value = value(of: "VGFILE|", in: line) { return .file(value) }
        if let value = value(of: "ERROR: ", in: line) { return .error(value) }
        return nil
    }

    private static func value(of prefix: String, in line: String) -> String? {
        line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : nil
    }

    private static func parseProgress(_ line: String) -> OutputEvent? {
        let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 9 else { return nil }
        var progress = TransferProgress()
        progress.downloadedBytes = int64(parts[2]) ?? 0
        progress.totalBytes = int64(parts[3]) ?? int64(parts[4])
        progress.bytesPerSecond = Double(parts[5])
        progress.etaSeconds = int64(parts[6]).map { Int($0) }
        progress.fragment = int64(parts[7]).map { Int($0) }
        progress.fragmentCount = int64(parts[8]).map { Int($0) }
        return .progress(progress)
    }

    /// yt-dlp prints "NA" for unknown values and sometimes floats for byte counts.
    private static func int64(_ text: String) -> Int64? {
        guard let value = Double(text), value.isFinite, value >= 0 else { return nil }
        return Int64(value)
    }
}
