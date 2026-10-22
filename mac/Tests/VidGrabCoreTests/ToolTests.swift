import Foundation
import Testing
@testable import VidGrabCore

private func json(_ object: Any) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

/// A fake executable: a shell script that prints `version`.
private func fakeTool(_ directory: URL, _ name: String, version: String = "1.0") throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: name)
    try Data("#!/bin/sh\necho \(version)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
}

struct ToolchainTests {
    @Test func prefersUpdatedYtDlpThenBundledThenSystem() throws {
        let dir = try TempDirectory()
        let updates = dir.url.appending(path: "updates")
        let bundled = dir.url.appending(path: "bundle")
        let system = dir.url.appending(path: "system")
        for name in ["yt-dlp", "ffmpeg", "deno"] {
            try fakeTool(bundled, name)
            try fakeTool(system, name)
        }

        var tools = try #require(Toolchain.locate(updates: updates, bundled: bundled, system: [system]))
        #expect(tools.ytDlp == bundled.appending(path: "yt-dlp"))
        #expect(tools.deno == bundled.appending(path: "deno"))

        try fakeTool(updates, "yt-dlp")
        tools = try #require(Toolchain.locate(updates: updates, bundled: bundled, system: [system]))
        #expect(tools.ytDlp == updates.appending(path: "yt-dlp"))
        #expect(tools.ffmpeg == bundled.appending(path: "ffmpeg")) // only yt-dlp is updated

        tools = try #require(Toolchain.locate(updates: nil, bundled: nil, system: [system]))
        #expect(tools.ytDlp == system.appending(path: "yt-dlp"))
        #expect(Toolchain.locate(updates: nil, bundled: nil, system: []) == nil)
    }

    @Test func pathListsEachToolDirectoryOnce() {
        let tools = Toolchain(ytDlp: URL(filePath: "/a/yt-dlp"), ffmpeg: URL(filePath: "/b/ffmpeg"), deno: URL(filePath: "/b/deno"))
        #expect(tools.environment["PATH"] == "/a:/b:/usr/bin:/bin:/usr/sbin:/sbin")
    }

    @Test func passesTheExactDenoToYtDlp() {
        let deno = URL(filePath: "/Apps/VidGrab.app/Contents/Resources/bin/deno")
        let url = URL(string: "https://example.com/v")!
        let download = YtDlpArguments.download(url: url, format: nil, directory: URL(filePath: "/tmp"), ffmpeg: nil, headerConfig: nil, jsRuntime: deno)
        #expect(download.containsPair("--js-runtimes", "deno:/Apps/VidGrab.app/Contents/Resources/bin/deno"))
        #expect(Array(download.suffix(2)) == ["--", url.absoluteString])
        #expect(YtDlpArguments.probe(url: url, headerConfig: nil, jsRuntime: deno).contains("--js-runtimes"))
        #expect(!YtDlpArguments.probe(url: url, headerConfig: nil).contains("--js-runtimes"))
    }

    @Test func readsAToolsVersion() async throws {
        let dir = try TempDirectory()
        try fakeTool(dir.url, "tool", version: "2026.10.21")
        #expect(await ToolVersion.read(dir.url.appending(path: "tool")) == "2026.10.21")
        #expect(await ToolVersion.read(dir.url.appending(path: "missing")) == nil)
    }

    @Test func builtInClientIDIsUsedUnlessOverridden() {
        var cloud = CloudSettings()
        #expect(cloud.clientID(for: .googleDrive, builtIn: "built.apps.googleusercontent.com") == "built.apps.googleusercontent.com")
        cloud.googleClientID = " mine.apps.googleusercontent.com "
        #expect(cloud.clientID(for: .googleDrive, builtIn: "built.apps.googleusercontent.com") == "mine.apps.googleusercontent.com")
        #expect(CloudSettings().clientID(for: .googleDrive, builtIn: "") == "")
    }
}

struct ToolUpdaterHelperTests {
    @Test func comparesDateVersions() {
        #expect(ToolUpdater.isNewer("2026.11.01", than: "2026.10.21"))
        #expect(ToolUpdater.isNewer("2026.10.21.1", than: "2026.10.21"))
        #expect(!ToolUpdater.isNewer("2026.10.21", than: "2026.10.21"))
        #expect(!ToolUpdater.isNewer("2026.09.30", than: "2026.10.21"))
        #expect(ToolUpdater.isVersion("2026.10.21") && !ToolUpdater.isVersion("v1;rm") && !ToolUpdater.isVersion("2026.10"))
    }

    @Test func findsTheChecksumForTheMacBuild() {
        let sums = """
        1111111111111111111111111111111111111111111111111111111111111111  yt-dlp
        7a6fe71d7d680f1fb0ac18d4949873d77db2859e90017c0f44bd94b23be4ee40  yt-dlp_macos
        2222222222222222222222222222222222222222222222222222222222222222  yt-dlp_macos.zip
        """
        #expect(ToolUpdater.expectedChecksum(sums, asset: "yt-dlp_macos") == "7a6fe71d7d680f1fb0ac18d4949873d77db2859e90017c0f44bd94b23be4ee40")
        #expect(ToolUpdater.expectedChecksum(sums, asset: "yt-dlp_linux") == nil)
        #expect(ToolUpdater.expectedChecksum("nothex  yt-dlp_macos", asset: "yt-dlp_macos") == nil)
    }

    @Test func acceptsOnlyAssetsFromYtDlpsOwnReleases() throws {
        func release(_ host: String, _ tag: String = "2026.11.01") -> Data {
            json(["tag_name": tag, "assets": [
                ["name": "yt-dlp_macos", "browser_download_url": "https://\(host)/yt-dlp/yt-dlp/releases/download/\(tag)/yt-dlp_macos"],
                ["name": "SHA2-256SUMS", "browser_download_url": "https://\(host)/yt-dlp/yt-dlp/releases/download/\(tag)/SHA2-256SUMS"],
            ]])
        }
        let ok = try ToolUpdater.parseRelease(release("github.com"))
        #expect(ok.version == "2026.11.01")
        #expect(throws: ToolUpdater.UpdateError.badRelease) { try ToolUpdater.parseRelease(release("evil.example")) }
        #expect(throws: ToolUpdater.UpdateError.badRelease) { try ToolUpdater.parseRelease(release("github.com", "latest")) }
    }
}

extension CloudNetworkTests {
@MainActor
@Suite
struct ToolUpdaterTests {
    private nonisolated static let tag = "2026.11.01"

    /// A fake GitHub serving a release whose "binary" is a script printing `reports`.
    private func server(reports: String = tag, tamper: Bool = false) -> MockServer {
        let binary = Data("#!/bin/sh\necho \(reports)\n".utf8)
        let checksum = tamper ? String(repeating: "0", count: 64) : ToolUpdater.sha256(binary)
        let base = "https://github.com/yt-dlp/yt-dlp/releases/download/\(Self.tag)"
        return MockServer { request in
            switch request.url.lastPathComponent {
            case "latest":
                return (200, [:], json(["tag_name": Self.tag, "assets": [
                    ["name": "yt-dlp_macos", "browser_download_url": "\(base)/yt-dlp_macos"],
                    ["name": "SHA2-256SUMS", "browser_download_url": "\(base)/SHA2-256SUMS"],
                ]]))
            case "SHA2-256SUMS": return (200, [:], Data("\(checksum)  yt-dlp_macos\n".utf8))
            case "yt-dlp_macos": return (200, [:], binary)
            default: return (404, [:], Data())
            }
        }
    }

    private func makeUpdater(_ dir: TempDirectory, _ server: MockServer, current: String?) throws -> ToolUpdater {
        let defaults = try #require(UserDefaults(suiteName: "vidgrab-updater-\(UUID().uuidString)"))
        let updater = ToolUpdater(session: server.session, directory: dir.url.appending(path: "bin"), defaults: defaults)
        updater.currentVersion = { current }
        return updater
    }

    @Test func installsAVerifiedNewerRelease() async throws {
        let dir = try TempDirectory()
        let updater = try makeUpdater(dir, server(), current: "2026.10.21")
        var installed = false
        updater.onInstalled = { installed = true }
        await updater.check()

        #expect(updater.status == .updated(Self.tag))
        #expect(installed)
        let tool = dir.url.appending(path: "bin/yt-dlp")
        #expect(await ToolVersion.read(tool) == Self.tag)
        // Nothing staged is left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.url.appending(path: "bin").path(percentEncoded: false)) == ["yt-dlp"])
    }

    @Test func rejectsAChecksumMismatch() async throws {
        let dir = try TempDirectory()
        let updater = try makeUpdater(dir, server(tamper: true), current: "2026.10.21")
        await updater.check()
        #expect(updater.status == .failed(ToolUpdater.UpdateError.checksumMismatch.localizedDescription))
        #expect(!FileManager.default.fileExists(atPath: dir.url.appending(path: "bin/yt-dlp").path(percentEncoded: false)))
    }

    @Test func rejectsABinaryReportingTheWrongVersion() async throws {
        let dir = try TempDirectory()
        let updater = try makeUpdater(dir, server(reports: "1999.01.01"), current: "2026.10.21")
        await updater.check()
        #expect(updater.status == .failed(ToolUpdater.UpdateError.versionMismatch("1999.01.01").localizedDescription))
        #expect(!FileManager.default.fileExists(atPath: dir.url.appending(path: "bin/yt-dlp").path(percentEncoded: false)))
    }

    @Test func doesNothingWhenAlreadyCurrent() async throws {
        let dir = try TempDirectory()
        let server = server()
        let updater = try makeUpdater(dir, server, current: Self.tag)
        await updater.check()
        #expect(updater.status == .upToDate(Self.tag))
        #expect(server.requests.count == 1) // only the release lookup
    }

    @Test func checksAtMostOncePerDay() async throws {
        let dir = try TempDirectory()
        let server = server()
        let updater = try makeUpdater(dir, server, current: Self.tag)
        await updater.check()
        updater.checkIfDue(enabled: true)
        updater.checkIfDue(enabled: true, now: Date().addingTimeInterval(60))
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.requests.count == 1)
    }
}
}
