import Foundation
import VidGrabCore

enum DownloadFormatting {
    static func status(of item: DownloadItem) -> String {
        let progress = item.progress
        switch item.state {
        case .queued:
            return "Waiting"
        case .running where item.isUploading:
            return uploadStatus(of: item)
        case .running where item.isPostProcessing:
            return "Finishing up"
        case .running:
            var parts = [transferred(progress)]
            if let speed = speed(of: progress) { parts.append(speed) }
            if let eta = progress.etaSeconds, let text = duration(eta) { parts.append("\(text) left") }
            return parts.joined(separator: " · ")
        case .paused:
            return progress.downloadedBytes > 0 ? "Paused · \(transferred(progress))" : "Paused"
        case .completed:
            return progress.totalBytes.map { "Done · \(bytes($0))" } ?? "Done"
        case .failed:
            return item.errorMessage ?? "Failed"
        case .cancelled:
            return "Cancelled"
        }
    }

    /// Short state name for badges: "42%", "Paused", "Done".
    static func badge(of item: DownloadItem) -> String {
        switch item.state {
        case .queued: "Waiting"
        case .running where item.isUploading: item.cloud?.fraction.map { "Uploading \(Int($0 * 100))%" } ?? "Uploading"
        case .running where item.isPostProcessing: "Finishing"
        case .running: item.progress.fraction.map { "\(Int($0 * 100))%" } ?? "Downloading"
        case .paused: "Paused"
        case .completed: item.cloud?.isUploaded == true ? "In \(item.cloud!.provider.displayName)" : "Done"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    /// "1080p · 12:34 · 413 MB · Today, 3:14 PM" for finished items.
    static func details(of item: DownloadItem) -> String {
        var parts: [String] = []
        if let cloud = item.cloud, cloud.isUploaded { parts.append(cloud.provider.displayName) }
        if let quality = quality(of: item.media) { parts.append(quality) }
        if let seconds = item.media?.durationSeconds { parts.append(clock(seconds)) }
        if let size = item.progress.totalBytes, size > 0 { parts.append(bytes(size)) }
        parts.append(date(item.finishedAt ?? item.createdAt))
        return parts.joined(separator: " · ")
    }

    /// "Uploading to Google Drive · 120 MB of 400 MB · 5 MB/s"
    static func uploadStatus(of item: DownloadItem) -> String {
        guard let cloud = item.cloud else { return "Uploading" }
        var parts = ["Uploading to \(cloud.provider.displayName)"]
        if let total = cloud.totalBytes {
            parts.append("\(bytes(cloud.uploadedBytes)) of \(bytes(total))")
        }
        if let speed = cloud.bytesPerSecond, speed > 0 {
            parts.append("\(bytes(Int64(speed)))/s")
        }
        return parts.joined(separator: " · ")
    }

    static func transferred(_ progress: TransferProgress) -> String {
        if let total = progress.totalBytes {
            return "\(bytes(progress.downloadedBytes)) of \(bytes(total))"
        }
        if let fragment = progress.fragment, let count = progress.fragmentCount {
            return "\(bytes(progress.downloadedBytes)) · part \(fragment) of \(count)"
        }
        return bytes(progress.downloadedBytes)
    }

    static func speed(of progress: TransferProgress) -> String? {
        guard let speed = progress.bytesPerSecond, speed > 0 else { return nil }
        return "\(bytes(Int64(speed)))/s"
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func duration(_ seconds: Int) -> String? {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = [.hour, .minute, .second]
        return formatter.string(from: TimeInterval(seconds))
    }

    /// Video length as a clock: "4:05" or "1:02:03".
    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let (h, m, s) = (total / 3600, total % 3600 / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "4K", "1080p", "720p" from the short side of the frame.
    static func quality(of media: MediaSummary?) -> String? {
        guard let width = media?.width, let height = media?.height, width > 0, height > 0 else { return nil }
        let short = min(width, height)
        switch short {
        case 2000...: return "4K"
        case 1400...: return "1440p"
        default: return "\(short)p"
        }
    }

    static func resolution(of media: MediaSummary?) -> String? {
        guard let width = media?.width, let height = media?.height else { return nil }
        let quality = quality(of: media).map { " (\($0))" } ?? ""
        return "\(width) × \(height)\(quality)"
    }

    static func date(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "Today, \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday, \(time)" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
