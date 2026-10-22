import Foundation
import Testing
import VidGrabProtocol
@testable import VidGrabCore

private func json(_ object: Any) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

private func folder(_ id: String, _ name: String) -> [String: Any] {
    ["id": id, "name": name, "mimeType": DriveFile.folderType]
}

private func video(_ id: String, _ name: String, size: String = "1000", modified: String = "2026-10-01T10:00:00.000Z") -> [String: Any] {
    ["id": id, "name": name, "mimeType": "video/mp4", "size": size, "modifiedTime": modified,
     "videoMediaMetadata": ["durationMillis": "61500", "width": 1920, "height": 1080],
     "thumbnailLink": "https://lh3.googleusercontent.com/abc=s220"]
}

/// The parent folder id from a Drive query like "'abc' in parents and ...".
private func parent(of url: URL) -> String? {
    let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
    guard let start = q.firstIndex(of: "'"), let end = q[q.index(after: start)...].firstIndex(of: "'") else { return nil }
    return String(q[q.index(after: start)..<end])
}

struct DriveModelTests {
    @Test func parsesDriveFileMetadata() throws {
        let file = try #require(DriveFile(json: video("v1", "Clip.mp4", size: "123456")))
        #expect(file.size == 123_456)
        #expect(file.durationSeconds == 61.5)
        #expect(file.width == 1920)
        #expect(file.isVideo && !file.isFolder)
        #expect(file.modifiedTime != nil)
        #expect(DriveFile(json: ["id": "bad id'", "name": "x", "mimeType": "video/mp4"]) == nil)
        #expect(DriveFile(json: ["id": "ok", "name": "x", "mimeType": "video/mp4", "thumbnailLink": "http://insecure"])?.thumbnailLink == nil)
    }

    @Test func validatesIDsBeforeTheyReachAQuery() {
        #expect(DriveAPI.isValidID("1AbC-_9"))
        #expect(DriveAPI.isValidID("root"))
        #expect(!DriveAPI.isValidID("x' or name contains '"))
        #expect(!DriveAPI.isValidID(""))
        #expect(DriveAPI.mediaURL(for: "a/b") == nil)
    }

    @Test func byteRangesClampToTheFile() {
        #expect(ByteRange.requested(offset: 0, length: 2, toEnd: false, size: 100) == ByteRange(start: 0, end: 1))
        #expect(ByteRange.requested(offset: 90, length: 50, toEnd: false, size: 100) == ByteRange(start: 90, end: 99))
        #expect(ByteRange.requested(offset: 10, length: 0, toEnd: true, size: 100)?.header == "bytes=10-99")
        #expect(ByteRange.requested(offset: 100, length: 1, toEnd: false, size: 100) == nil)
        #expect(ByteRange.requested(offset: 5, length: 0, toEnd: false, size: 100) == nil)
    }

    @Test func literalTemplatesCannotEscapeTheFolder() {
        #expect(YtDlpArguments.literalTemplate("Trip 100%.mp4") == "Trip 100%%.mp4")
        #expect(YtDlpArguments.literalTemplate("../../etc/passwd") == "_.._etc_passwd.%(ext)s")
        #expect(YtDlpArguments.literalTemplate("clip") == "clip.%(ext)s")
        #expect(YtDlpArguments.literalTemplate(" . ") == "video.%(ext)s")
    }

    @Test func libraryConsentAddsReadScopeIncrementally() throws {
        let config = try OAuthConfiguration.google(clientID: "1.apps.googleusercontent.com", includeLibrary: true)
        #expect(config.requestsLibrary)
        #expect(config.scopes.contains(OAuthConfiguration.driveReadScope))
        #expect(config.extraParameters["include_granted_scopes"] == "true")
        #expect(try !OAuthConfiguration.google(clientID: "1.apps.googleusercontent.com").requestsLibrary)
    }

    @Test func thumbnailLinksAskForALargerSize() {
        let url = URL(string: "https://lh3.googleusercontent.com/abc=s220")!
        #expect(DriveLibrary.largerThumbnail(url).absoluteString.hasSuffix("=s640"))
    }
}

extension CloudNetworkTests {
@MainActor
@Suite
struct DriveLibraryTests {
    /// Drive tree: Movies { a.mp4, Trips { b.mov, loop -> Movies } }, Other { secret.mp4 }.
    private func server() -> MockServer {
        MockServer { request in
            if request.url.path() == "/token" {
                return (200, [:], json(["access_token": "t", "expires_in": 3600, "scope": "\(OAuthConfiguration.driveReadScope) https://www.googleapis.com/auth/drive.file"]))
            }
            switch parent(of: request.url) {
            case "movies": return (200, [:], json(["files": [video("a", "a.mp4"), folder("trips", "Trips"), ["id": "doc", "name": "notes", "mimeType": "text/plain"]]]))
            case "trips": return (200, [:], json(["files": [video("b", "b.mov", modified: "2026-10-05T10:00:00Z"), folder("movies", "Movies again")]]))
            case "other": return (200, [:], json(["files": [video("secret", "secret.mp4")]]))
            default: return (404, [:], Data())
            }
        }
    }

    private func makeLibrary(_ dir: TempDirectory, server: MockServer, scopes: [String]) throws -> (DriveLibrary, DownloadManager) {
        let secrets = MemorySecretStore()
        let account = CloudAccount(provider: .googleDrive, email: "me@example.com", refreshToken: "r", accessToken: "t", expiresAt: Date().addingTimeInterval(3600), scopes: scopes)
        try secrets.write(JSONEncoder().encode(account), for: "googleDrive")
        let accounts = CloudAccounts(secrets: secrets, session: server.session)

        var settings = AppSettings(downloadDirectory: dir.url)
        settings.cloud.enabled = true
        settings.cloud.libraryEnabled = true
        settings.cloud.googleClientID = "1.apps.googleusercontent.com"
        settings.cloud.libraryFolders = [DriveFolderRef(id: "movies", name: "Movies")]
        let manager = DownloadManager(stateFile: dir.url.appending(path: "s.json"), settings: settings, toolchain: nil, cloudAccounts: accounts)
        return (DriveLibrary(manager: manager, accounts: accounts, session: server.session, directory: dir.url), manager)
    }

    private func waitForScan(_ library: DriveLibrary) async throws {
        for _ in 0..<200 where library.isScanning {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func scansChosenFoldersRecursivelyAndOnlyThose() async throws {
        let dir = try TempDirectory()
        let (library, _) = try makeLibrary(dir, server: server(), scopes: [OAuthConfiguration.driveReadScope])
        library.refresh()
        try await waitForScan(library)

        #expect(library.videos.map(\.id) == ["b", "a"]) // newest first; the loop back to Movies is visited once
        #expect(library.videos.first?.path == ["Movies", "Trips"])
        #expect(library.lastError == nil)
        #expect(throws: Never.self) { try library.checkAccess("a") }
        #expect(throws: DriveLibraryError.outsideChosenFolders) { try library.checkAccess("secret") }
        #expect(throws: DriveLibraryError.outsideChosenFolders) { try library.download("secret") }

        // The index is cached for the next launch, metadata only, private to this user.
        let cache = dir.url.appending(path: "drive-index.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: cache.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func removingAFolderRevokesItsVideosImmediately() async throws {
        let dir = try TempDirectory()
        let (library, _) = try makeLibrary(dir, server: server(), scopes: [OAuthConfiguration.driveReadScope])
        library.refresh()
        try await waitForScan(library)
        library.setFolders([])
        #expect(library.videos.isEmpty)
        #expect(throws: DriveLibraryError.outsideChosenFolders) { try library.checkAccess("a") }
    }

    @Test func libraryNeedsTheReadScope() throws {
        let dir = try TempDirectory()
        let (library, _) = try makeLibrary(dir, server: server(), scopes: ["https://www.googleapis.com/auth/drive.file"])
        #expect(!library.hasAccess)
        #expect(throws: DriveLibraryError.unavailable) { try library.checkAccess("a") }
    }

    @Test func downloadQueuesTheDriveFileUnderItsName() async throws {
        let dir = try TempDirectory()
        let (library, manager) = try makeLibrary(dir, server: server(), scopes: [OAuthConfiguration.driveReadScope])
        library.refresh()
        try await waitForScan(library)

        let id = try library.download("a")
        let item = try #require(manager.item(id))
        #expect(item.driveFileID == "a")
        #expect(item.fixedFilename == "a.mp4")
        #expect(item.sourceURL.absoluteString == "https://www.googleapis.com/drive/v3/files/a?alt=media&supportsAllDrives=true")
        #expect(try library.download("a") == id) // no duplicate while active
    }

    @Test func positionsIgnoreTheVeryStartAndEnd() async throws {
        let dir = try TempDirectory()
        let (library, _) = try makeLibrary(dir, server: server(), scopes: [OAuthConfiguration.driveReadScope])
        library.refresh()
        try await waitForScan(library)
        library.savePosition(30, for: "a", duration: 600)
        #expect(library.position(for: "a") == 30)
        library.savePosition(595, for: "a", duration: 600)
        #expect(library.position(for: "a") == nil)
        library.savePosition(30, for: "secret", duration: 600)
        #expect(library.position(for: "secret") == nil)
    }

    @Test func declinedLibraryScopeKeepsUploadAccess() async throws {
        let server = MockServer { request in
            if request.url.path() == "/token" {
                return (200, [:], json(["access_token": "a", "refresh_token": "r", "expires_in": 3600, "scope": "https://www.googleapis.com/auth/drive.file openid"]))
            }
            return (200, [:], json(["email": "me@example.com"]))
        }
        let accounts = CloudAccounts(secrets: MemorySecretStore(), session: server.session)
        let config = try OAuthConfiguration.google(clientID: "1.apps.googleusercontent.com", includeLibrary: true)
        let request = config.authorizationRequest(state: "s")
        await #expect(throws: OAuthError.libraryPermissionDenied) {
            try await accounts.completeSignIn(request, callback: URL(string: "\(config.redirectURI)?code=c&state=s")!)
        }
        #expect(accounts.email(for: .googleDrive) == "me@example.com")
        #expect(!accounts.hasScope(.googleDrive, OAuthConfiguration.driveReadScope))
        #expect(accounts.hasScope(.googleDrive, "https://www.googleapis.com/auth/drive.file"))
    }
}
}
