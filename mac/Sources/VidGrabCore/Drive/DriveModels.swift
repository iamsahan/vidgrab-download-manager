import Foundation

/// A folder the user chose for the Drive Library.
public struct DriveFolderRef: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// The top of "My Drive".
    public static let myDrive = DriveFolderRef(id: "root", name: "My Drive")
}

/// File metadata from Drive v3, limited to what the library shows.
public struct DriveFile: Codable, Sendable, Hashable, Identifiable {
    public static let folderType = "application/vnd.google-apps.folder"

    public var id: String
    public var name: String
    public var mimeType: String
    public var size: Int64?
    public var modifiedTime: Date?
    public var webViewLink: URL?
    public var thumbnailLink: URL?
    public var durationSeconds: Double?
    public var width: Int?
    public var height: Int?

    public var isFolder: Bool { mimeType == Self.folderType }
    public var isVideo: Bool { mimeType.hasPrefix("video/") }

    public init(id: String, name: String, mimeType: String, size: Int64? = nil, modifiedTime: Date? = nil,
                webViewLink: URL? = nil, thumbnailLink: URL? = nil, durationSeconds: Double? = nil,
                width: Int? = nil, height: Int? = nil) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.size = size
        self.modifiedTime = modifiedTime
        self.webViewLink = webViewLink
        self.thumbnailLink = thumbnailLink
        self.durationSeconds = durationSeconds
        self.width = width
        self.height = height
    }

    /// Parses one entry of a `files.list` response. Drive sends sizes and durations as strings.
    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, DriveAPI.isValidID(id),
              let name = json["name"] as? String,
              let mimeType = json["mimeType"] as? String
        else { return nil }
        self.init(id: id, name: name, mimeType: mimeType)
        size = (json["size"] as? String).flatMap(Int64.init)
        modifiedTime = (json["modifiedTime"] as? String).flatMap(Self.parseDate)
        webViewLink = Self.httpsURL(json["webViewLink"])
        thumbnailLink = Self.httpsURL(json["thumbnailLink"])
        if let video = json["videoMediaMetadata"] as? [String: Any] {
            durationSeconds = (video["durationMillis"] as? String).flatMap(Double.init).map { $0 / 1000 }
            width = video["width"] as? Int
            height = video["height"] as? Int
        }
    }

    private static func httpsURL(_ value: Any?) -> URL? {
        guard let text = value as? String, let url = URL(string: text), url.scheme == "https" else { return nil }
        return url
    }

    private static func parseDate(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

/// A video found inside one of the chosen folders.
public struct DriveVideo: Codable, Sendable, Hashable, Identifiable {
    public var file: DriveFile
    /// The chosen folder it was found under.
    public var rootID: String
    /// Folder names from the chosen folder down to the video's folder.
    public var path: [String]

    public var id: String { file.id }

    public init(file: DriveFile, rootID: String, path: [String]) {
        self.file = file
        self.rootID = rootID
        self.path = path
    }
}

/// The scanned contents of the chosen folders, cached between launches (metadata only).
public struct DriveIndex: Codable, Sendable, Equatable {
    public var roots: [DriveFolderRef]
    public var videos: [DriveVideo]
    public var scannedAt: Date
    /// True when the scan stopped at the folder or video limit.
    public var truncated: Bool
}

public enum DriveLibraryError: Error, Equatable, LocalizedError {
    case unavailable
    case outsideChosenFolders
    case unplayable

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "The Drive Library is off or Google Drive isn't connected."
        case .outsideChosenFolders:
            "This file isn't in one of your chosen Drive folders."
        case .unplayable:
            "This format can't be streamed on macOS. Download it to your Mac to watch it."
        }
    }
}
