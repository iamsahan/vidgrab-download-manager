import Foundation
import UniformTypeIdentifiers

public struct RemoteFile: Sendable, Equatable {
    public var id: String
    public var name: String
    public var webURL: URL?
}

/// Uploads a finished file to Google Drive using its resumable upload protocol. The file is read in fixed-size chunks (never fully in memory); after a network
/// error or server hiccup the uploader asks the server how much it already has and continues
/// from there, with exponential backoff.
public struct CloudUploader: Sendable {
    public typealias TokenProvider = @Sendable (_ forceRefresh: Bool) async throws -> String
    public typealias Progress = @Sendable (_ sent: Int64, _ total: Int64) -> Void

    /// Drive chunks must be multiples of 256 KiB.
    static let driveChunk = 32 * 256 * 1024
    static let folderName = "VidGrab"

    let session: URLSession
    let chunkSizeOverride: Int?
    let maxAttempts: Int
    let backoff: @Sendable (Int) -> Duration

    public init(session: URLSession = .shared) {
        self.init(session: session, chunkSize: nil, maxAttempts: 6) { attempt in .seconds(min(30, 1 << attempt)) }
    }

    init(session: URLSession, chunkSize: Int?, maxAttempts: Int, backoff: @escaping @Sendable (Int) -> Duration) {
        self.session = session
        self.chunkSizeOverride = chunkSize
        self.maxAttempts = maxAttempts
        self.backoff = backoff
    }

    public func upload(file: URL, name: String, to provider: CloudProvider, token: @escaping TokenProvider, progress: @escaping Progress) async throws -> RemoteFile {
        let path = file.path(percentEncoded: false)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber else {
            throw CloudError.fileMissing
        }
        let total = size.int64Value
        guard total > 0 else { throw CloudError.emptyFile }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"

        do {
            let target: ResumableTarget
            switch provider {
            case .googleDrive:
                target = try await driveTarget(name: name, size: total, mime: mime, token: token)
            }
            progress(0, total)
            return try await transfer(file, size: total, chunkSize: chunkSizeOverride ?? target.chunkSize, target: target, progress: progress)
        } catch CloudError.http(403, let message) where Self.isScopeError(message) {
            throw CloudError.permissionMissing(provider)
        }
    }

    /// Google's "Request had insufficient authentication scopes."
    static func isScopeError(_ message: String) -> Bool {
        let text = message.lowercased()
        return text.contains("insufficient") && text.contains("scope")
    }

    // MARK: - Shared resumable loop

    enum ChunkOutcome: Sendable {
        /// The server now holds bytes up to (not including) this offset.
        case received(Int64)
        case complete(RemoteFile)
        /// Transient failure (5xx, 429, expired token): back off, then resync with `status`.
        case retry
    }

    struct ResumableTarget: Sendable {
        var chunkSize: Int
        var send: @Sendable (_ offset: Int64, _ chunk: Data, _ total: Int64) async throws -> ChunkOutcome
        var status: @Sendable (_ total: Int64) async throws -> ChunkOutcome
    }

    func transfer(_ file: URL, size: Int64, chunkSize: Int, target: ResumableTarget, progress: Progress) async throws -> RemoteFile {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }

        var offset: Int64 = 0
        var failures = 0
        while true {
            try Task.checkCancellation()
            var outcome: ChunkOutcome
            do {
                try handle.seek(toOffset: UInt64(offset))
                let chunk = try handle.read(upToCount: Int(min(Int64(chunkSize), size - offset))) ?? Data()
                outcome = try await target.send(offset, chunk, size)
            } catch is URLError {
                outcome = .retry
            }

            switch outcome {
            case .complete(let remote):
                progress(size, size)
                return remote
            case .received(let next):
                guard next > offset || next == size else { throw CloudError.invalidResponse }
                offset = next
                failures = 0
                progress(offset, size)
            case .retry:
                failures += 1
                guard failures < maxAttempts else { throw CloudError.interrupted }
                try await Task.sleep(for: backoff(failures))
                // Resync: the server may have stored part or all of the last chunk.
                if case .some(let state) = try? await target.status(size) {
                    switch state {
                    case .complete(let remote):
                        progress(size, size)
                        return remote
                    case .received(let next):
                        offset = next
                        progress(offset, size)
                    case .retry:
                        break
                    }
                }
            }
        }
    }

    // MARK: - Google Drive

    private func driveTarget(name: String, size: Int64, mime: String, token: @escaping TokenProvider) async throws -> ResumableTarget {
        let folder = try await driveFolder(token: token)
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,name,webViewLink")!)
        start.httpMethod = "POST"
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue(mime, forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        let metadata = try JSONSerialization.data(withJSONObject: ["name": name, "parents": [folder]])
        let (data, response) = try await authorized(start, body: metadata, token: token)
        guard response.statusCode == 200,
              let location = response.value(forHTTPHeaderField: "Location"),
              let sessionURL = URL(string: location), sessionURL.scheme == "https"
        else { throw CloudError.http(response.statusCode, HTTP.errorMessage(data)) }

        let http = HTTP(session: session)
        let interpret: @Sendable (Data, HTTPURLResponse) throws -> ChunkOutcome = { data, response in
            switch response.statusCode {
            case 200, 201:
                return .complete(try Self.remoteFile(data, urlKey: "webViewLink"))
            case 308:
                return .received(Self.driveCommitted(response.value(forHTTPHeaderField: "Range")))
            case 401, 408, 429, 500...599:
                return .retry
            default:
                throw CloudError.http(response.statusCode, HTTP.errorMessage(data))
            }
        }
        @Sendable func request(range: String) async throws -> URLRequest {
            var request = URLRequest(url: sessionURL)
            request.httpMethod = "PUT"
            request.setValue(range, forHTTPHeaderField: "Content-Range")
            request.setValue("Bearer \(try await token(false))", forHTTPHeaderField: "Authorization")
            return request
        }
        return ResumableTarget(
            chunkSize: Self.driveChunk,
            send: { offset, chunk, total in
                let request = try await request(range: "bytes \(offset)-\(offset + Int64(chunk.count) - 1)/\(total)")
                let (data, response) = try await http.send(request, body: chunk)
                if response.statusCode == 401 { _ = try await token(true) }
                return try interpret(data, response)
            },
            status: { total in
                let (data, response) = try await http.send(try await request(range: "bytes */\(total)"), body: Data())
                return try interpret(data, response)
            }
        )
    }

    /// The app's "VidGrab" folder. With the drive.file scope the query only sees folders this
    /// app created, so another folder with the same name is never touched.
    private func driveFolder(token: @escaping TokenProvider) async throws -> String {
        var query = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        query.queryItems = [
            URLQueryItem(name: "q", value: "name = '\(Self.folderName)' and mimeType = 'application/vnd.google-apps.folder' and trashed = false"),
            URLQueryItem(name: "fields", value: "files(id)"),
            URLQueryItem(name: "spaces", value: "drive"),
        ]
        let (data, response) = try await authorized(URLRequest(url: query.url!), body: nil, token: token)
        guard response.statusCode == 200 else { throw CloudError.http(response.statusCode, HTTP.errorMessage(data)) }
        if let files = try HTTP.json(data)["files"] as? [[String: Any]], let id = files.first?["id"] as? String {
            return id
        }

        var create = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files?fields=id")!)
        create.httpMethod = "POST"
        create.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        let body = try JSONSerialization.data(withJSONObject: ["name": Self.folderName, "mimeType": "application/vnd.google-apps.folder"])
        let (created, createResponse) = try await authorized(create, body: body, token: token)
        guard createResponse.statusCode == 200, let id = try HTTP.json(created)["id"] as? String else {
            throw CloudError.http(createResponse.statusCode, HTTP.errorMessage(created))
        }
        return id
    }

    /// Next offset from Drive's `Range: bytes=0-N` header (absent means nothing stored yet).
    static func driveCommitted(_ range: String?) -> Int64 {
        guard let range, let end = range.split(separator: "-").last, let last = Int64(end) else { return 0 }
        return last + 1
    }

    // MARK: - Helpers

    static func remoteFile(_ data: Data, urlKey: String) throws -> RemoteFile {
        let object = try HTTP.json(data)
        guard let id = object["id"] as? String else { throw CloudError.invalidResponse }
        let link = (object[urlKey] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        return RemoteFile(id: id, name: object["name"] as? String ?? "", webURL: link)
    }

    private func authorized(_ request: URLRequest, body: Data?, token: TokenProvider) async throws -> (Data, HTTPURLResponse) {
        try await HTTP(session: session).authorized(request, body: body, token: token)
    }
}
