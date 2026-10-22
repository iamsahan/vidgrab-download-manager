import Foundation
import Testing
import VidGrabProtocol
@testable import VidGrabCore

// MARK: - Fake HTTP server

/// Answers URLSession requests in-process. Tests using it are serialized.
final class MockServer: @unchecked Sendable {
    struct Request {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data
    }
    typealias Handler = @Sendable (Request) -> (status: Int, headers: [String: String], body: Data)

    nonisolated(unsafe) private static var current: MockServer?
    private static let lock = NSLock()

    private let lock = NSLock()
    private let handler: Handler
    private var log: [Request] = []

    init(_ handler: @escaping Handler) {
        self.handler = handler
        Self.lock.withLock { Self.current = self }
    }

    var requests: [Request] { lock.withLock { log } }

    var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func respond(to request: Request) -> (Int, [String: String], Data) {
        guard let server = lock.withLock({ current }) else { return (500, [:], Data()) }
        server.lock.withLock { server.log.append(request) }
        let reply = server.handler(request)
        return (reply.status, reply.headers, reply.body)
    }
}

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let (status, headers, data) = MockServer.respond(to: .init(
            method: request.httpMethod ?? "GET",
            url: request.url!,
            headers: request.allHTTPHeaderFields ?? [:],
            body: body
        ))
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func json(_ object: Any) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

private func makeFile(_ dir: TempDirectory, _ contents: String, name: String = "clip.mp4") throws -> URL {
    let url = dir.url.appending(path: name)
    try Data(contents.utf8).write(to: url)
    return url
}

/// Collects progress callbacks from the uploader.
private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []
    func add(_ value: Int64) { lock.withLock { values.append(value) } }
    var all: [Int64] { lock.withLock { values } }
}

// MARK: - OAuth

struct OAuthTests {
    @Test func pkceMatchesRFC7636Example() {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(PKCE.generate().verifier.count >= 43)
        #expect(PKCE.generate() != PKCE.generate())
    }

    @Test func googleConfigurationUsesReversedClientIDRedirect() throws {
        let config = try OAuthConfiguration.google(clientID: " 1234-abc.apps.googleusercontent.com ")
        #expect(config.redirectURI == "com.googleusercontent.apps.1234-abc:/oauth2redirect")
        #expect(config.callbackScheme == "com.googleusercontent.apps.1234-abc")
        #expect(config.scopes.contains("https://www.googleapis.com/auth/drive.file"))
        #expect(!config.scopes.contains("https://www.googleapis.com/auth/drive"))
    }

    @Test(arguments: ["", "abc", "evil.com/x.apps.googleusercontent.com", ".apps.googleusercontent.com"])
    func rejectsBadGoogleClientIDs(_ id: String) {
        #expect(throws: OAuthError.invalidClientID(.googleDrive)) { try OAuthConfiguration.google(clientID: id) }
    }

    @Test func authorizationURLCarriesPKCEAndState() throws {
        let config = try OAuthConfiguration.google(clientID: "1.apps.googleusercontent.com")
        let request = config.authorizationRequest(pkce: PKCE(verifier: "v"), state: "s1")
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(request.url.host() == "accounts.google.com")
        #expect(query["code_challenge"] == PKCE(verifier: "v").challenge)
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["state"] == "s1")
        #expect(query["response_type"] == "code")
        #expect(query["client_secret"] == nil)
    }

    @Test func callbackParsingChecksStateAndErrors() throws {
        let config = try OAuthConfiguration.google(clientID: "1.apps.googleusercontent.com")
        let base = config.redirectURI
        #expect(try config.authorizationCode(from: URL(string: "\(base)?code=abc&state=s1")!, expecting: "s1") == "abc")
        #expect(throws: OAuthError.stateMismatch) {
            try config.authorizationCode(from: URL(string: "\(base)?code=abc&state=other")!, expecting: "s1")
        }
        #expect(throws: OAuthError.denied("access_denied")) {
            try config.authorizationCode(from: URL(string: "\(base)?error=access_denied&state=s1")!, expecting: "s1")
        }
        #expect(throws: OAuthError.malformedResponse) {
            try config.authorizationCode(from: URL(string: "https://evil.example/?code=abc&state=s1")!, expecting: "s1")
        }
    }

    @Test func formBodyEscapesReservedCharacters() {
        let body = String(decoding: FormBody.encode(["code": "a+b/c=&d", "grant_type": "authorization_code"]), as: UTF8.self)
        #expect(body == "code=a%2Bb%2Fc%3D%26d&grant_type=authorization_code")
    }
}

// MARK: - Uploads

/// Every test that talks to MockServer lives under this one serialized suite, since the
/// fake server is process-wide.
@Suite(.serialized)
struct CloudNetworkTests {}

extension CloudNetworkTests {
@Suite
struct CloudUploaderTests {
    private func uploader(_ server: MockServer, chunk: Int = 4) -> CloudUploader {
        CloudUploader(session: server.session, chunkSize: chunk, maxAttempts: 4) { _ in .zero }
    }

    @Test func driveUploadResumesAfterServerError() async throws {
        let dir = try TempDirectory()
        let file = try makeFile(dir, "0123456789")
        let failedOnce = ProgressLog()
        let server = MockServer { request in
            switch (request.method, request.url.host() ?? "", request.headers["Content-Range"]) {
            case ("GET", _, _):
                return (200, [:], json(["files": []]))
            case ("POST", _, _) where request.url.path() == "/drive/v3/files":
                return (200, [:], json(["id": "folder1"]))
            case ("POST", _, _):
                return (200, ["Location": "https://upload.example/session1"], Data())
            case ("PUT", _, "bytes 0-3/10"?):
                return (308, ["Range": "bytes=0-3"], Data())
            case ("PUT", _, "bytes 4-7/10"?):
                failedOnce.add(1)
                return (503, [:], Data())
            case ("PUT", _, "bytes */10"?):
                return (308, ["Range": "bytes=0-7"], Data()) // the server kept the chunk after all
            case ("PUT", _, "bytes 8-9/10"?):
                return (200, [:], json(["id": "f1", "name": "clip.mp4", "webViewLink": "https://drive.google.com/file/d/f1/view"]))
            default:
                return (400, [:], json(["error": ["message": "unexpected \(request.method) \(request.url)"]]))
            }
        }
        let progress = ProgressLog()
        let remote = try await uploader(server).upload(file: file, name: "clip.mp4", to: .googleDrive, token: { _ in "tok" }) { sent, _ in
            progress.add(sent)
        }

        #expect(remote == RemoteFile(id: "f1", name: "clip.mp4", webURL: URL(string: "https://drive.google.com/file/d/f1/view")))
        #expect(progress.all.last == 10)
        #expect(failedOnce.all.count == 1)

        let requests = server.requests
        let start = try #require(requests.first { $0.method == "POST" && $0.url.host() == "www.googleapis.com" && $0.url.path().hasPrefix("/upload") })
        #expect(start.headers["X-Upload-Content-Length"] == "10")
        #expect(start.headers["X-Upload-Content-Type"] == "video/mp4")
        let metadata = try JSONSerialization.jsonObject(with: start.body) as? [String: Any]
        #expect(metadata?["parents"] as? [String] == ["folder1"])
        #expect(requests.allSatisfy { $0.headers["Authorization"] == "Bearer tok" })
        let chunks = requests.filter { $0.method == "PUT" && !$0.body.isEmpty }.map { String(decoding: $0.body, as: UTF8.self) }
        #expect(chunks == ["0123", "4567", "89"])
    }

    @Test func driveRefreshesTokenOnceOn401() async throws {
        let dir = try TempDirectory()
        let file = try makeFile(dir, "ab")
        let server = MockServer { request in
            if request.method == "GET" {
                return request.headers["Authorization"] == "Bearer fresh" ? (200, [:], json(["files": [["id": "folder1"]]])) : (401, [:], Data())
            }
            if request.method == "POST" { return (200, ["Location": "https://upload.example/s"], Data()) }
            return (200, [:], json(["id": "f2", "name": "clip.mp4"]))
        }
        let refreshes = ProgressLog()
        let remote = try await uploader(server).upload(file: file, name: "clip.mp4", to: .googleDrive, token: { force in
            if force { refreshes.add(1) }
            return refreshes.all.isEmpty ? "stale" : "fresh"
        }) { _, _ in }
        #expect(remote.id == "f2")
        #expect(refreshes.all.count == 1)
    }

    @Test func givesUpAfterRepeatedFailures() async throws {
        let dir = try TempDirectory()
        let file = try makeFile(dir, "0123")
        let server = MockServer { request in
            switch request.method {
            case "GET": (200, [:], json(["files": [["id": "folder1"]]]))
            case "POST": (200, ["Location": "https://upload.example/s"], Data())
            default: (503, [:], Data()) // every chunk and every status check fails
            }
        }
        await #expect(throws: CloudError.interrupted) {
            try await uploader(server).upload(file: file, name: "x.mp4", to: .googleDrive, token: { _ in "tok" }) { _, _ in }
        }
    }

    @Test func rejectsMissingAndEmptyFiles() async throws {
        let dir = try TempDirectory()
        let server = MockServer { _ in (500, [:], Data()) }
        await #expect(throws: CloudError.fileMissing) {
            try await uploader(server).upload(file: dir.url.appending(path: "nope.mp4"), name: "n", to: .googleDrive, token: { _ in "t" }) { _, _ in }
        }
        let empty = try makeFile(dir, "")
        await #expect(throws: CloudError.emptyFile) {
            try await uploader(server).upload(file: empty, name: "n", to: .googleDrive, token: { _ in "t" }) { _, _ in }
        }
    }

    @Test func parsesProviderRangeHeaders() throws {
        #expect(CloudUploader.driveCommitted("bytes=0-524287") == 524_288)
        #expect(CloudUploader.driveCommitted(nil) == 0)
        #expect(CloudUploader.driveCommitted("bytes=0-0") == 1)
    }
}
}

// MARK: - Accounts and pipeline

extension CloudNetworkTests {
@MainActor
@Suite
struct CloudAccountsTests {
    private func storeAccount(_ secrets: MemorySecretStore, expiresIn: TimeInterval) throws {
        let account = CloudAccount(provider: .googleDrive, email: "me@example.com", refreshToken: "refresh-1", accessToken: "old", expiresAt: Date().addingTimeInterval(expiresIn))
        try secrets.write(JSONEncoder().encode(account), for: CloudProvider.googleDrive.rawValue)
    }

    @Test func loadsAccountsAndRefreshesExpiredTokensOnce() async throws {
        let secrets = MemorySecretStore()
        try storeAccount(secrets, expiresIn: -10)
        let server = MockServer { request in
            let body = String(decoding: request.body, as: UTF8.self)
            guard body.contains("grant_type=refresh_token"), body.contains("refresh_token=refresh-1") else { return (400, [:], Data()) }
            return (200, [:], json(["access_token": "new", "expires_in": 3600]))
        }
        let accounts = CloudAccounts(secrets: secrets, session: server.session)
        #expect(accounts.email(for: .googleDrive) == "me@example.com")
        #expect(accounts.connectedProviders == [.googleDrive])

        async let a = accounts.accessToken(for: .googleDrive, clientID: "1.apps.googleusercontent.com")
        async let b = accounts.accessToken(for: .googleDrive, clientID: "1.apps.googleusercontent.com")
        #expect(try await [a, b] == ["new", "new"])
        #expect(server.requests.count == 1)

        // The refreshed token is reused, and persisted.
        #expect(try await accounts.accessToken(for: .googleDrive, clientID: "1.apps.googleusercontent.com") == "new")
        #expect(server.requests.count == 1)
        let saved = try JSONDecoder().decode(CloudAccount.self, from: #require(secrets.read("googleDrive")))
        #expect(saved.accessToken == "new")
    }

    @Test func revokedRefreshTokenDisconnects() async throws {
        let secrets = MemorySecretStore()
        try storeAccount(secrets, expiresIn: -10)
        let server = MockServer { _ in (400, [:], json(["error": "invalid_grant"])) }
        let accounts = CloudAccounts(secrets: secrets, session: server.session)
        await #expect(throws: CloudError.reconnectNeeded(.googleDrive)) {
            try await accounts.accessToken(for: .googleDrive, clientID: "1.apps.googleusercontent.com")
        }
        #expect(accounts.connectedProviders.isEmpty)
        #expect(secrets.read("googleDrive") == nil)
    }

    @Test func finishedDownloadIsUploadedAndLocalCopyRemoved() async throws {
        let dir = try TempDirectory()
        let file = try makeFile(dir, "0123456789")
        let secrets = MemorySecretStore()
        try storeAccount(secrets, expiresIn: 3600)
        let server = MockServer { request in
            switch request.method {
            case "GET": return (200, [:], json(["files": [["id": "folder1"]]]))
            case "POST": return (200, ["Location": "https://upload.example/s"], Data())
            default: return (200, [:], json(["id": "f9", "name": "clip.mp4", "webViewLink": "https://drive.google.com/file/d/f9/view"]))
            }
        }

        // A job whose download already finished, waiting only for its upload.
        var item = DownloadItem(sourceURL: URL(string: "https://example.com/v")!, pageURL: nil, title: "Clip", format: nil, directory: dir.url)
        item.outputFile = file
        item.cloud = CloudUpload(provider: .googleDrive, keepLocalCopy: false)
        let state = dir.url.appending(path: "state.json")
        try JSONEncoder().encode([item]).write(to: state)

        var settings = AppSettings(downloadDirectory: dir.url)
        settings.cloud.enabled = true
        settings.cloud.googleClientID = "1.apps.googleusercontent.com"
        let accounts = CloudAccounts(secrets: secrets, session: server.session)
        let manager = DownloadManager(
            stateFile: state,
            settings: settings,
            toolchain: Toolchain(ytDlp: URL(filePath: "/usr/bin/true"), ffmpeg: nil),
            cloudAccounts: accounts,
            uploader: CloudUploader(session: server.session, chunkSize: 4, maxAttempts: 2) { _ in .zero }
        )
        #expect(manager.availableDestinations == [.local, .googleDrive])

        for _ in 0..<200 where manager.item(item.id)?.state != .completed {
            try await Task.sleep(for: .milliseconds(10))
        }

        let done = try #require(manager.item(item.id))
        #expect(done.state == .completed)
        #expect(done.cloud?.remoteID == "f9")
        #expect(done.cloud?.remoteURL?.host() == "drive.google.com")
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    @Test func cloudDestinationsNeedTheFeatureEnabled() throws {
        let dir = try TempDirectory()
        let secrets = MemorySecretStore()
        try storeAccount(secrets, expiresIn: 3600)
        let manager = DownloadManager(
            stateFile: dir.url.appending(path: "s.json"),
            settings: AppSettings(downloadDirectory: dir.url),
            toolchain: nil,
            cloudAccounts: CloudAccounts(secrets: secrets)
        )
        #expect(manager.availableDestinations == [.local])

        var settings = manager.settings
        settings.cloud.enabled = true
        settings.cloud.defaultDestination = .googleDrive
        manager.update(settings: settings)
        #expect(manager.availableDestinations == [.local, .googleDrive])
        #expect(manager.defaultDestination == .googleDrive)

        // Turning cloud uploads off falls back to this Mac even though Drive stays the saved default.
        settings.cloud.enabled = false
        manager.update(settings: settings)
        #expect(manager.availableDestinations == [.local])
        #expect(manager.defaultDestination == .local)
    }
}
}

extension CloudNetworkTests {
@MainActor
@Suite
struct CloudPermissionTests {
    @Test func signInWithoutDriveAccessIsRefused() async throws {
        let secrets = MemorySecretStore()
        let server = MockServer { request in
            if request.url.host() == "oauth2.googleapis.com", request.url.path() == "/token" {
                return (200, [:], json(["access_token": "a", "refresh_token": "r", "expires_in": 3600, "scope": "openid https://www.googleapis.com/auth/userinfo.email"]))
            }
            return (200, [:], json(["email": "me@example.com"]))
        }
        let accounts = CloudAccounts(secrets: secrets, session: server.session)
        let config = try OAuthConfiguration.google(clientID: "1.apps.googleusercontent.com")
        let request = config.authorizationRequest(state: "s")
        await #expect(throws: OAuthError.uploadPermissionDenied(.googleDrive)) {
            try await accounts.completeSignIn(request, callback: URL(string: "\(config.redirectURI)?code=c&state=s")!)
        }
        #expect(accounts.connectedProviders.isEmpty)
        #expect(secrets.read("googleDrive") == nil)
        #expect(server.requests.contains { $0.url.path() == "/revoke" })
    }

    @Test func signInWithDriveAccessConnects() async throws {
        let server = MockServer { request in
            if request.url.path() == "/token" {
                return (200, [:], json(["access_token": "a", "refresh_token": "r", "expires_in": 3600, "scope": "https://www.googleapis.com/auth/drive.file openid"]))
            }
            return (200, [:], json(["email": "me@example.com"]))
        }
        let accounts = CloudAccounts(secrets: MemorySecretStore(), session: server.session)
        let config = try OAuthConfiguration.google(clientID: "1.apps.googleusercontent.com")
        let request = config.authorizationRequest(state: "s")
        try await accounts.completeSignIn(request, callback: URL(string: "\(config.redirectURI)?code=c&state=s")!)
        #expect(accounts.email(for: .googleDrive) == "me@example.com")
    }

    @Test func insufficientScopeUploadReportsMissingPermission() async throws {
        let dir = try TempDirectory()
        let file = try makeFile(dir, "abc")
        let server = MockServer { _ in
            (403, [:], json(["error": ["message": "Request had insufficient authentication scopes."]]))
        }
        let uploader = CloudUploader(session: server.session, chunkSize: 4, maxAttempts: 2) { _ in .zero }
        await #expect(throws: CloudError.permissionMissing(.googleDrive)) {
            try await uploader.upload(file: file, name: "a.mp4", to: .googleDrive, token: { _ in "t" }) { _, _ in }
        }
    }

    @Test func recognisesGrantedScopes() throws {
        let google = try OAuthConfiguration.google(clientID: "1.apps.googleusercontent.com")
        #expect(google.grantsUpload("openid https://www.googleapis.com/auth/drive.file"))
        #expect(!google.grantsUpload("openid email"))
        #expect(google.grantsUpload(nil))
    }
}
}
