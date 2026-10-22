import Foundation
import VidGrabProtocol

public enum CloudProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case googleDrive

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .googleDrive: "Google Drive"
        }
    }

    /// Where uploads land in the user's storage.
    public var folderDescription: String {
        switch self {
        case .googleDrive: "My Drive / VidGrab"
        }
    }

    public var destination: SaveDestination {
        switch self {
        case .googleDrive: .googleDrive
        }
    }

    public init?(_ destination: SaveDestination) {
        switch destination {
        case .local: return nil
        case .googleDrive: self = .googleDrive
        }
    }
}

extension SaveDestination {
    public var displayName: String {
        CloudProvider(self)?.displayName ?? "This Mac"
    }
}

public enum CloudError: Error, Equatable, LocalizedError {
    case disabled
    case notConnected(CloudProvider)
    case reconnectNeeded(CloudProvider)
    case permissionMissing(CloudProvider)
    case fileMissing
    case emptyFile
    case interrupted
    case http(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .disabled:
            "Cloud uploads are turned off in Settings."
        case .notConnected(let provider):
            "\(provider.displayName) isn't connected. Connect it in Settings > Cloud."
        case .reconnectNeeded(let provider):
            "\(provider.displayName) access expired. Reconnect it in Settings > Cloud."
        case .permissionMissing(let provider):
            "VidGrab isn't allowed to add files to \(provider.displayName). Connect again in Settings > Cloud and allow file access."
        case .fileMissing:
            "The downloaded file is missing, so it can't be uploaded."
        case .emptyFile:
            "The downloaded file is empty."
        case .interrupted:
            "The connection kept dropping. Try again when your network is stable."
        case .http(let status, let message):
            message.isEmpty ? "The server returned an error (\(status))." : "\(message) (\(status))"
        case .invalidResponse:
            "The server sent an unexpected reply."
        }
    }
}
