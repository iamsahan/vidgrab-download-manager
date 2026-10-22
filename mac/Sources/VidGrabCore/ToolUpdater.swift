import CryptoKit
import Foundation
import Observation
import os

/// Keeps yt-dlp current. Sites change often and yt-dlp ships fixes every few weeks, so a copy
/// frozen inside the app would slowly stop working.
///
/// A new release is installed only if every check passes:
/// 1. it comes from yt-dlp's own GitHub releases (host and path are checked);
/// 2. its version is newer than the one in use (no downgrades);
/// 3. its SHA-256 matches the release's published SHA2-256SUMS;
/// 4. it runs and reports that same version.
/// It is then swapped in atomically, so a failed update never leaves a broken yt-dlp behind.
@MainActor
@Observable
public final class ToolUpdater {
    public enum Status: Equatable, Sendable {
        case idle
        case checking
        case downloading(String)
        case upToDate(String)
        case updated(String)
        case failed(String)

        public var isBusy: Bool {
            switch self {
            case .checking, .downloading: true
            default: false
            }
        }
    }

    public private(set) var status: Status = .idle
    public private(set) var lastChecked: Date?

    /// The version of the yt-dlp currently in use, or nil if unknown.
    @ObservationIgnored public var currentVersion: @MainActor () async -> String? = { nil }
    @ObservationIgnored public var onInstalled: (@MainActor () -> Void)?

    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let releaseURL: URL
    @ObservationIgnored private let log = Logger(subsystem: "dev.vidgrab.app", category: "updates")

    nonisolated static let checkInterval: TimeInterval = 24 * 60 * 60
    nonisolated static let asset = "yt-dlp_macos"
    nonisolated static let maxBytes = 200 * 1024 * 1024
    private static let lastCheckedKey = "toolsLastChecked"

    public init(
        session: URLSession = .shared,
        directory: URL = AppPaths.toolsDirectory,
        defaults: UserDefaults = .standard,
        releaseURL: URL = URL(string: "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest")!
    ) {
        self.session = session
        self.directory = directory
        self.defaults = defaults
        self.releaseURL = releaseURL
        lastChecked = defaults.object(forKey: Self.lastCheckedKey) as? Date
    }

    /// Checks if automatic updates are on and the last check was over a day ago.
    public func checkIfDue(enabled: Bool, now: Date = Date()) {
        guard enabled, !status.isBusy, now.timeIntervalSince(lastChecked ?? .distantPast) >= Self.checkInterval else { return }
        Task { await check() }
    }

    public func check() async {
        guard !status.isBusy else { return }
        status = .checking
        do {
            let release = try await latestRelease()
            lastChecked = Date()
            defaults.set(lastChecked, forKey: Self.lastCheckedKey)

            if let current = await currentVersion(), !Self.isNewer(release.version, than: current) {
                status = .upToDate(current)
                return
            }
            status = .downloading(release.version)
            try await install(release)
            status = .updated(release.version)
            log.info("installed yt-dlp \(release.version, privacy: .public)")
            onInstalled?()
        } catch {
            status = .failed(error.localizedDescription)
            log.error("yt-dlp update failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Steps

    struct Release: Equatable {
        var version: String
        var binary: URL
        var checksums: URL
    }

    enum UpdateError: Error, LocalizedError, Equatable {
        case badRelease
        case checksumMissing
        case checksumMismatch
        case tooLarge
        case versionMismatch(String?)

        var errorDescription: String? {
            switch self {
            case .badRelease: "The yt-dlp release information looked wrong, so nothing was installed."
            case .checksumMissing: "The release didn't publish a checksum for the macOS build."
            case .checksumMismatch: "The download didn't match the published checksum and was discarded."
            case .tooLarge: "The download was unexpectedly large and was discarded."
            case .versionMismatch(let reported): "The new yt-dlp reported version \(reported ?? "nothing") instead of the expected one, so it wasn't installed."
            }
        }
    }

    private func latestRelease() async throws -> Release {
        var request = URLRequest(url: releaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("VidGrab", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.badRelease }
        return try Self.parseRelease(data)
    }

    private func install(_ release: Release) async throws {
        let sums = try await download(release.checksums, limit: 64 * 1024)
        guard let expected = Self.expectedChecksum(String(decoding: sums, as: UTF8.self), asset: Self.asset) else {
            throw UpdateError.checksumMissing
        }
        let binary = try await download(release.binary, limit: Self.maxBytes)
        guard Self.sha256(binary) == expected else { throw UpdateError.checksumMismatch }

        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path(percentEncoded: false))
        let staged = directory.appending(path: ".yt-dlp-\(UUID().uuidString).download")
        guard fm.createFile(atPath: staged.path(percentEncoded: false), contents: binary, attributes: [.posixPermissions: 0o755]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? fm.removeItem(at: staged) }

        let reported = await ToolVersion.read(staged)
        guard reported == release.version else { throw UpdateError.versionMismatch(reported) }

        // rename(2) replaces the old file in one step; running downloads keep the old copy.
        let target = directory.appending(path: "yt-dlp")
        guard rename(staged.path(percentEncoded: false), target.path(percentEncoded: false)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func download(_ url: URL, limit: Int) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("VidGrab", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.badRelease }
        guard data.count <= limit else { throw UpdateError.tooLarge }
        return data
    }

    // MARK: - Pure helpers

    /// Reads the GitHub "latest release" JSON, accepting only assets from yt-dlp's own releases.
    nonisolated static func parseRelease(_ data: Data) throws -> Release {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String, isVersion(tag),
              let assets = object["assets"] as? [[String: Any]]
        else { throw UpdateError.badRelease }

        func asset(_ name: String) -> URL? {
            guard let entry = assets.first(where: { $0["name"] as? String == name }),
                  let text = entry["browser_download_url"] as? String,
                  let url = URL(string: text),
                  url.scheme == "https", url.host() == "github.com",
                  url.path().hasPrefix("/yt-dlp/yt-dlp/releases/download/\(tag)/")
            else { return nil }
            return url
        }
        guard let binary = asset(Self.asset), let checksums = asset("SHA2-256SUMS") else { throw UpdateError.badRelease }
        return Release(version: tag, binary: binary, checksums: checksums)
    }

    /// yt-dlp versions are dates with optional build numbers: 2026.10.21 or 2026.10.21.1.
    nonisolated static func isVersion(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return (3...4).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The hash for `asset` in a "<sha256>  <name>" checksum list.
    nonisolated static func expectedChecksum(_ sums: String, asset: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, parts[1] == asset || parts[1] == "*" + asset else { continue }
            let hash = parts[0].lowercased()
            guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { return nil }
            return hash
        }
        return nil
    }

    nonisolated static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
