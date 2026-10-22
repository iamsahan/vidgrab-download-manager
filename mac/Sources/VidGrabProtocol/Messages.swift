import Foundation

/// Wire protocol shared by the browser extension, the native messaging host and the app.
/// Keep in sync with docs/PROTOCOL.md and the extension's protocol module.
public enum BridgeProtocol {
    public static let version = 1
    public static let hostName = "dev.vidgrab.host"
    /// Chrome caps host-to-extension messages at 1 MB; the same cap applies in every direction.
    public static let maxMessageBytes = 1_048_576
}

/// Where a finished download ends up.
public enum SaveDestination: String, Codable, Sendable, CaseIterable {
    case local
    case googleDrive
}

public enum RequestType: String, Codable, Sendable {
    case ping
    case probe
    case enqueue
    /// Progress of jobs this extension enqueued.
    case jobs
}

/// A media resource as seen by the browser: the URL to fetch plus the context needed to fetch it.
public struct MediaRef: Codable, Sendable, Equatable {
    public var url: String
    public var pageUrl: String?
    /// Request headers for this one resource (cookie, referer, user-agent, origin only).
    public var headers: [String: String]?

    public init(url: String, pageUrl: String? = nil, headers: [String: String]? = nil) {
        self.url = url
        self.pageUrl = pageUrl
        self.headers = headers
    }
}

public struct BridgeRequest: Codable, Sendable, Equatable {
    public var v: Int
    public var id: String
    public var type: RequestType
    public var media: MediaRef?
    /// yt-dlp format selector taken from a previous probe; nil means best available.
    public var format: String?
    public var title: String?
    /// Job ids for a `jobs` request.
    public var jobIds: [String]?
    /// Where an `enqueue` should be saved; nil means the app's default.
    public var destination: SaveDestination?

    public init(
        v: Int = BridgeProtocol.version,
        id: String,
        type: RequestType,
        media: MediaRef? = nil,
        format: String? = nil,
        title: String? = nil,
        jobIds: [String]? = nil,
        destination: SaveDestination? = nil
    ) {
        self.v = v
        self.id = id
        self.type = type
        self.media = media
        self.format = format
        self.title = title
        self.jobIds = jobIds
        self.destination = destination
    }
}

public enum ErrorCode: String, Codable, Sendable {
    case invalidRequest = "invalid_request"
    case appUnavailable = "app_unavailable"
    case toolMissing = "tool_missing"
    case drmProtected = "drm_protected"
    case probeFailed = "probe_failed"
    case destinationUnavailable = "destination_unavailable"
    case internalError = "internal_error"
}

public struct BridgeError: Codable, Sendable, Equatable {
    public var code: ErrorCode
    public var message: String

    public init(code: ErrorCode, message: String) {
        self.code = code
        self.message = message
    }
}

/// One downloadable quality offered to the user.
public struct FormatOption: Codable, Sendable, Equatable {
    /// yt-dlp format selector that produces this option.
    public var selector: String
    public var height: Int?
    public var ext: String
    public var vcodec: String?
    public var approxBytes: Int64?
    public var audioOnly: Bool

    public init(selector: String, height: Int?, ext: String, vcodec: String?, approxBytes: Int64?, audioOnly: Bool) {
        self.selector = selector
        self.height = height
        self.ext = ext
        self.vcodec = vcodec
        self.approxBytes = approxBytes
        self.audioOnly = audioOnly
    }
}

public struct ProbeResult: Codable, Sendable, Equatable {
    public var title: String
    public var durationSeconds: Double?
    public var thumbnail: String?
    public var options: [FormatOption]

    public init(title: String, durationSeconds: Double?, thumbnail: String?, options: [FormatOption]) {
        self.title = title
        self.durationSeconds = durationSeconds
        self.thumbnail = thumbnail
        self.options = options
    }
}

public struct AppInfo: Codable, Sendable, Equatable {
    public var version: String
    public var toolsReady: Bool
    /// Destinations the user can pick right now: always local, plus connected cloud accounts.
    public var destinations: [SaveDestination]
    public var defaultDestination: SaveDestination

    public init(version: String, toolsReady: Bool, destinations: [SaveDestination] = [.local], defaultDestination: SaveDestination = .local) {
        self.version = version
        self.toolsReady = toolsReady
        self.destinations = destinations
        self.defaultDestination = defaultDestination
    }
}

public enum JobState: String, Codable, Sendable {
    case queued, running, paused, completed, failed, cancelled
    /// The job was removed from the app's list.
    case missing
}

public struct JobStatus: Codable, Sendable, Equatable {
    public var id: String
    public var state: JobState
    public var title: String
    public var fraction: Double?
    public var bytesPerSecond: Double?
    public var postProcessing: Bool
    public var error: String?
    public var destination: SaveDestination
    /// True while a finished download is being sent to cloud storage.
    public var uploading: Bool
    /// Link to the file in cloud storage once uploaded.
    public var remoteUrl: String?

    public init(
        id: String,
        state: JobState,
        title: String,
        fraction: Double? = nil,
        bytesPerSecond: Double? = nil,
        postProcessing: Bool = false,
        error: String? = nil,
        destination: SaveDestination = .local,
        uploading: Bool = false,
        remoteUrl: String? = nil
    ) {
        self.id = id
        self.state = state
        self.title = title
        self.fraction = fraction
        self.bytesPerSecond = bytesPerSecond
        self.postProcessing = postProcessing
        self.error = error
        self.destination = destination
        self.uploading = uploading
        self.remoteUrl = remoteUrl
    }
}

public struct BridgeResponse: Codable, Sendable, Equatable {
    public var v: Int
    public var id: String
    public var ok: Bool
    public var error: BridgeError?
    public var app: AppInfo?
    public var probe: ProbeResult?
    public var jobId: String?
    public var jobs: [JobStatus]?

    public init(id: String, ok: Bool, error: BridgeError? = nil) {
        self.v = BridgeProtocol.version
        self.id = id
        self.ok = ok
        self.error = error
    }

    public static func success(id: String) -> BridgeResponse {
        BridgeResponse(id: id, ok: true)
    }

    public static func failure(id: String, _ code: ErrorCode, _ message: String) -> BridgeResponse {
        BridgeResponse(id: id, ok: false, error: BridgeError(code: code, message: message))
    }

    /// Encoded form; falls back to a fixed error payload if encoding ever fails.
    public func encoded() -> Data {
        if let data = try? JSONEncoder().encode(self) { return data }
        return Data(#"{"v":1,"id":"","ok":false,"error":{"code":"internal_error","message":"encoding failed"}}"#.utf8)
    }
}
