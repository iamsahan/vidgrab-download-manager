import Foundation
import VidGrabProtocol

public struct TransferProgress: Codable, Sendable, Equatable {
    public var downloadedBytes: Int64 = 0
    public var totalBytes: Int64?
    public var bytesPerSecond: Double?
    public var etaSeconds: Int?
    public var fragment: Int?
    public var fragmentCount: Int?

    public init() {}

    /// 0...1 when known: from bytes if the size is known, otherwise from fragment counts.
    public var fraction: Double? {
        if let totalBytes, totalBytes > 0 {
            return min(1, Double(downloadedBytes) / Double(totalBytes))
        }
        if let fragment, let fragmentCount, fragmentCount > 0 {
            return min(1, Double(fragment) / Double(fragmentCount))
        }
        return nil
    }
}

/// Facts about a finished file, read from the file itself after download.
public struct MediaSummary: Codable, Sendable, Equatable {
    public var durationSeconds: Double?
    public var width: Int?
    public var height: Int?
    public var videoCodec: String?

    public init(durationSeconds: Double? = nil, width: Int? = nil, height: Int? = nil, videoCodec: String? = nil) {
        self.durationSeconds = durationSeconds
        self.width = width
        self.height = height
        self.videoCodec = videoCodec
    }
}

/// Upload of a finished download to cloud storage.
public struct CloudUpload: Codable, Sendable, Equatable {
    public var provider: CloudProvider
    public var keepLocalCopy: Bool
    public var isUploading = false
    public var uploadedBytes: Int64 = 0
    public var totalBytes: Int64?
    public var bytesPerSecond: Double?
    public var remoteID: String?
    public var remoteURL: URL?

    public init(provider: CloudProvider, keepLocalCopy: Bool) {
        self.provider = provider
        self.keepLocalCopy = keepLocalCopy
    }

    public var isUploaded: Bool { remoteID != nil }

    public var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(uploadedBytes) / Double(totalBytes))
    }
}

public struct DownloadItem: Codable, Identifiable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        case queued, running, paused, completed, failed, cancelled

        public var isFinished: Bool {
            self == .completed || self == .failed || self == .cancelled
        }
    }

    public let id: UUID
    public var sourceURL: URL
    public var pageURL: URL?
    public var title: String
    /// yt-dlp format selector; nil means best available.
    public var format: String?
    public var directory: URL
    public var state: State = .queued
    public var progress = TransferProgress()
    /// True while ffmpeg merges or remuxes after the transfer.
    public var isPostProcessing = false
    /// Final file name yt-dlp is producing; used to clean up partial files on cancel.
    public var workingFile: URL?
    public var outputFile: URL?
    public var errorMessage: String?
    public var media: MediaSummary?
    /// Set when the download should end up in cloud storage.
    public var cloud: CloudUpload?
    /// Set for "Download to Mac" from the Drive Library; the job fetches the file from Drive.
    public var driveFileID: String?
    /// Exact output name, used instead of the filename style (Drive files keep their names).
    public var fixedFilename: String?
    /// Title the browser supplied (the page title), kept so yt-dlp's placeholder name for a bare
    /// stream ("master") can be replaced on every attempt, including retries.
    public var requestedTitle: String?
    public let createdAt: Date
    public var finishedAt: Date?

    public init(id: UUID = UUID(), sourceURL: URL, pageURL: URL?, title: String, format: String?, directory: URL, createdAt: Date = Date()) {
        self.id = id
        self.sourceURL = sourceURL
        self.pageURL = pageURL
        self.title = title
        self.format = format
        self.directory = directory
        self.createdAt = createdAt
    }

    /// The site the video came from, without "www.".
    public var host: String {
        let host = (pageURL ?? sourceURL).host() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    public var destination: SaveDestination {
        cloud?.provider.destination ?? .local
    }

    public var isUploading: Bool {
        state == .running && cloud?.isUploading == true
    }

    /// Download finished but the upload hasn't, so a resume should only upload.
    public var needsUploadOnly: Bool {
        guard let cloud, !cloud.isUploaded, let outputFile else { return false }
        return FileManager.default.fileExists(atPath: outputFile.path(percentEncoded: false))
    }

    /// True while the job is waiting, downloading or paused.
    public var isActive: Bool {
        state == .queued || state == .running || state == .paused
    }
}
