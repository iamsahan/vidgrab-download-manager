import Foundation
import VidGrabProtocol

/// Optional cloud uploads. Off until the user turns it on in Settings > Cloud.
public struct CloudSettings: Codable, Sendable, Equatable {
    public var enabled = false
    public var defaultDestination: SaveDestination = .local
    /// Keep the downloaded file on this Mac after a successful upload.
    public var keepLocalCopy = false
    /// Google OAuth client ID (a public identifier, not a secret).
    public var googleClientID = ""
    /// Drive Library: browse and stream videos from chosen Google Drive folders.
    public var libraryEnabled = false
    public var libraryFolders: [DriveFolderRef] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        defaultDestination = (try? c.decodeIfPresent(SaveDestination.self, forKey: .defaultDestination)) ?? .local
        keepLocalCopy = try c.decodeIfPresent(Bool.self, forKey: .keepLocalCopy) ?? false
        googleClientID = try c.decodeIfPresent(String.self, forKey: .googleClientID) ?? ""
        libraryEnabled = try c.decodeIfPresent(Bool.self, forKey: .libraryEnabled) ?? false
        libraryFolders = (try? c.decodeIfPresent([DriveFolderRef].self, forKey: .libraryFolders)) ?? []
    }

    /// Client ID built into the app from config/cloud.env (a public identifier, not a secret).
    public static var builtInGoogleClientID: String {
        ((Bundle.main.object(forInfoDictionaryKey: "VGGoogleClientID") as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The user's own client ID when set, otherwise the built-in one.
    public func clientID(for provider: CloudProvider, builtIn: String = CloudSettings.builtInGoogleClientID) -> String {
        switch provider {
        case .googleDrive:
            let own = googleClientID.trimmingCharacters(in: .whitespacesAndNewlines)
            return own.isEmpty ? builtIn : own
        }
    }
}

/// How downloaded files are named.
public enum FilenameStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case titleAndID
    case title
    case siteFolder

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .titleAndID: "Title [id]"
        case .title: "Title"
        case .siteFolder: "Site folder / Title [id]"
        }
    }

    /// yt-dlp output template. Titles are capped in bytes to stay under filesystem limits.
    public var template: String {
        switch self {
        case .titleAndID: "%(title).180B [%(id)s].%(ext)s"
        case .title: "%(title).200B.%(ext)s"
        case .siteFolder: "%(extractor_key)s/%(title).180B [%(id)s].%(ext)s"
        }
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public static let concurrencyRange = 1...8
    /// Speed limit choices in bytes per second; nil means unlimited.
    public static let speedLimitChoices: [Int64?] = [nil, 1_000_000, 2_000_000, 5_000_000, 10_000_000, 25_000_000]

    public var downloadDirectory: URL
    public var maxConcurrentDownloads: Int
    /// Per-download cap in bytes per second; nil means unlimited.
    public var speedLimit: Int64?
    public var filenameStyle: FilenameStyle
    public var notifyWhenFinished: Bool
    public var showMenuBarIcon: Bool
    public var showInDock: Bool
    /// Install new yt-dlp releases automatically (checksum-verified).
    public var autoUpdateTools: Bool
    public var cloud: CloudSettings

    public init(
        downloadDirectory: URL = AppPaths.defaultDownloadDirectory,
        maxConcurrentDownloads: Int = 3,
        speedLimit: Int64? = nil,
        filenameStyle: FilenameStyle = .titleAndID,
        notifyWhenFinished: Bool = true,
        showMenuBarIcon: Bool = true,
        showInDock: Bool = true,
        autoUpdateTools: Bool = true,
        cloud: CloudSettings = CloudSettings()
    ) {
        self.downloadDirectory = downloadDirectory
        self.maxConcurrentDownloads = maxConcurrentDownloads
        self.speedLimit = speedLimit
        self.filenameStyle = filenameStyle
        self.notifyWhenFinished = notifyWhenFinished
        self.showMenuBarIcon = showMenuBarIcon
        self.showInDock = showInDock
        self.autoUpdateTools = autoUpdateTools
        self.cloud = cloud
    }

    /// Missing keys fall back to defaults so settings saved by older versions still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        downloadDirectory = try c.decodeIfPresent(URL.self, forKey: .downloadDirectory) ?? defaults.downloadDirectory
        maxConcurrentDownloads = try c.decodeIfPresent(Int.self, forKey: .maxConcurrentDownloads) ?? defaults.maxConcurrentDownloads
        speedLimit = try c.decodeIfPresent(Int64.self, forKey: .speedLimit)
        filenameStyle = (try? c.decodeIfPresent(FilenameStyle.self, forKey: .filenameStyle)) ?? defaults.filenameStyle
        notifyWhenFinished = try c.decodeIfPresent(Bool.self, forKey: .notifyWhenFinished) ?? defaults.notifyWhenFinished
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? defaults.showMenuBarIcon
        showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? defaults.showInDock
        autoUpdateTools = try c.decodeIfPresent(Bool.self, forKey: .autoUpdateTools) ?? defaults.autoUpdateTools
        cloud = (try? c.decodeIfPresent(CloudSettings.self, forKey: .cloud)) ?? CloudSettings()
    }

    /// Clamps values into range and keeps at least one way to reach the app.
    public func normalized() -> AppSettings {
        var out = self
        out.maxConcurrentDownloads = maxConcurrentDownloads.clamped(to: Self.concurrencyRange)
        if let limit = speedLimit, limit <= 0 { out.speedLimit = nil }
        if !showMenuBarIcon && !showInDock { out.showInDock = true }
        return out
    }

    private static let key = "settings"

    public static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return settings.normalized()
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
