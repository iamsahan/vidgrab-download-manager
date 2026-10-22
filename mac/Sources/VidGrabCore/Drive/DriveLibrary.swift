import Foundation
import Observation
import os
import VidGrabProtocol

/// The Drive Library: videos from the folders the user chose, with streaming, thumbnails,
/// playback positions and "Download to Mac".
///
/// Access is limited to the chosen folders here, in the app: Google's read-only token could see
/// more, so every stream, thumbnail and download goes through `checkAccess`, which only allows
/// files the last scan found inside those folders.
@MainActor
@Observable
public final class DriveLibrary {
    public private(set) var videos: [DriveVideo] = []
    public private(set) var isScanning = false
    public private(set) var lastError: String?
    public private(set) var scannedAt: Date?
    public private(set) var truncated = false
    /// Seconds watched per file id.
    public private(set) var positions: [String: Double] = [:]

    @ObservationIgnored private let manager: DownloadManager
    @ObservationIgnored private let accounts: CloudAccounts
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let indexFile: URL
    @ObservationIgnored private let positionsFile: URL
    @ObservationIgnored private var allowed: Set<String> = []
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var positionsSave: Task<Void, Never>?
    @ObservationIgnored private let thumbnails = NSCache<NSString, NSData>()
    @ObservationIgnored private let log = Logger(subsystem: "dev.vidgrab.app", category: "drive-library")

    public init(manager: DownloadManager, accounts: CloudAccounts, session: URLSession = .shared, directory: URL = SharedPaths.supportDirectory) {
        self.manager = manager
        self.accounts = accounts
        self.session = session
        indexFile = directory.appending(path: "drive-index.json")
        positionsFile = directory.appending(path: "drive-positions.json")
        thumbnails.countLimit = 500

        if let data = try? Data(contentsOf: positionsFile), let saved = try? JSONDecoder().decode([String: Double].self, from: data) {
            positions = saved
        }
        // Reuse the last scan only if it was made for the folders chosen now.
        if isEnabled, let data = try? Data(contentsOf: indexFile),
           let index = try? JSONDecoder().decode(DriveIndex.self, from: data), index.roots == folders {
            apply(index)
        }
    }

    // MARK: - State

    public var isEnabled: Bool { manager.settings.cloud.enabled && manager.settings.cloud.libraryEnabled }
    public var isConnected: Bool { accounts.email(for: .googleDrive) != nil }
    public var hasAccess: Bool { accounts.hasScope(.googleDrive, OAuthConfiguration.driveReadScope) }
    public var isAvailable: Bool { isEnabled && isConnected && hasAccess }
    public var folders: [DriveFolderRef] { manager.settings.cloud.libraryFolders }

    public var continueWatching: [DriveVideo] {
        videos.filter { positions[$0.id] != nil }
    }

    public func video(_ id: String) -> DriveVideo? {
        videos.first { $0.id == id }
    }

    public func position(for id: String) -> Double? {
        positions[id]
    }

    // MARK: - Commands

    public func setEnabled(_ enabled: Bool) {
        var settings = manager.settings
        settings.cloud.libraryEnabled = enabled
        manager.update(settings: settings)
        if enabled { refresh() } else { clearLocalData() }
    }

    public func setFolders(_ folders: [DriveFolderRef]) {
        var settings = manager.settings
        settings.cloud.libraryFolders = folders.filter { DriveAPI.isValidID($0.id) }
        manager.update(settings: settings)
        // Videos from removed folders must stop being reachable straight away.
        let kept = Set(self.folders.map(\.id))
        apply(DriveIndex(roots: self.folders, videos: videos.filter { kept.contains($0.rootID) }, scannedAt: scannedAt ?? Date(), truncated: truncated))
        refresh()
    }

    /// Rescans the chosen folders in the background.
    public func refresh() {
        guard isAvailable, !folders.isEmpty else {
            if folders.isEmpty { apply(DriveIndex(roots: [], videos: [], scannedAt: Date(), truncated: false)) }
            return
        }
        scanTask?.cancel()
        isScanning = true
        lastError = nil
        let roots = folders
        let api = makeAPI()
        scanTask = Task { [weak self] in
            do {
                let index = try await FolderScanner.scan(roots: roots, api: api)
                guard !Task.isCancelled, let self, index.roots == self.folders else { return }
                self.apply(index)
                self.save(index)
            } catch is CancellationError {
                return
            } catch {
                self?.lastError = error.localizedDescription
                self?.log.error("scan failed: \(String(describing: error), privacy: .public)")
            }
            self?.isScanning = false
        }
    }

    /// Folders at a location, for the folder browser.
    public func browse(_ location: DriveAPI.Location) async throws -> [DriveFile] {
        guard isConnected, hasAccess else { throw DriveLibraryError.unavailable }
        return try await makeAPI().folders(in: location)
    }

    /// Forgets the scan, thumbnails and positions. Used when the library is turned off.
    public func clearLocalData() {
        scanTask?.cancel()
        isScanning = false
        videos = []
        allowed = []
        positions = [:]
        scannedAt = nil
        thumbnails.removeAllObjects()
        try? FileManager.default.removeItem(at: indexFile)
        try? FileManager.default.removeItem(at: positionsFile)
    }

    // MARK: - Access-checked operations

    public func checkAccess(_ id: String) throws {
        guard isAvailable else { throw DriveLibraryError.unavailable }
        guard allowed.contains(id) else { throw DriveLibraryError.outsideChosenFolders }
    }

    public func makeStreamer(for id: String) throws -> DriveStreamer {
        try checkAccess(id)
        guard let file = video(id)?.file, let size = file.size else { throw DriveLibraryError.unplayable }
        return try DriveStreamer(fileID: id, size: size, mimeType: file.mimeType, token: tokenProvider())
    }

    public func thumbnail(for video: DriveVideo) async -> Data? {
        guard (try? checkAccess(video.id)) != nil, let link = video.file.thumbnailLink else { return nil }
        if let hit = thumbnails.object(forKey: video.id as NSString) { return hit as Data }
        guard let data = try? await makeAPI().thumbnail(Self.largerThumbnail(link)) else { return nil }
        thumbnails.setObject(data as NSData, forKey: video.id as NSString)
        return data
    }

    @discardableResult
    public func download(_ id: String) throws -> UUID {
        try checkAccess(id)
        guard let file = video(id)?.file else { throw DriveLibraryError.outsideChosenFolders }
        return try manager.enqueueDriveFile(file)
    }

    public func savePosition(_ seconds: Double, for id: String, duration: Double?) {
        guard allowed.contains(id), seconds.isFinite else { return }
        // Near the start or the end means "not in progress".
        if seconds < 5 || (duration.map { seconds > $0 - 10 } ?? false) {
            positions[id] = nil
        } else {
            positions[id] = seconds
        }
        positionsSave?.cancel()
        positionsSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.write(self.positions, to: self.positionsFile)
        }
    }

    // MARK: - Helpers

    private func apply(_ index: DriveIndex) {
        videos = index.videos
        allowed = Set(index.videos.map(\.id))
        scannedAt = index.scannedAt
        truncated = index.truncated
    }

    private func save(_ index: DriveIndex) {
        write(index, to: indexFile)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        do {
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
        } catch {
            log.error("could not save \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func tokenProvider() -> CloudUploader.TokenProvider {
        let accounts = self.accounts
        let clientID = manager.settings.cloud.clientID(for: .googleDrive)
        return { force in try await accounts.accessToken(for: .googleDrive, clientID: clientID, forceRefresh: force) }
    }

    private func makeAPI() -> DriveAPI {
        DriveAPI(session: session, token: tokenProvider())
    }

    /// Drive thumbnail links end in "=s220"; ask for a sharper one for the grid.
    nonisolated static func largerThumbnail(_ url: URL) -> URL {
        let text = url.absoluteString
        guard let range = text.range(of: #"=s\d+$"#, options: .regularExpression) else { return url }
        return URL(string: text.replacingCharacters(in: range, with: "=s640")) ?? url
    }
}
