import Foundation

/// Read-only Google Drive v3 calls used by the Drive Library.
public struct DriveAPI: Sendable {
    static let fields = "id,name,mimeType,size,modifiedTime,webViewLink,thumbnailLink,videoMediaMetadata(durationMillis,width,height)"
    static let maxPages = 50

    let session: URLSession
    let token: CloudUploader.TokenProvider

    public init(session: URLSession = .shared, token: @escaping CloudUploader.TokenProvider) {
        self.session = session
        self.token = token
    }

    /// Where the folder browser is looking.
    public enum Location: Hashable, Sendable {
        case myDrive
        case sharedWithMe
        case folder(DriveFolderRef)
    }

    /// Drive ids are URL-safe base64-like strings ("root" included). Anything else is rejected
    /// before it can reach a query string.
    public static func isValidID(_ id: String) -> Bool {
        (1...200).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Folders at a location, for the folder browser.
    public func folders(in location: Location) async throws -> [DriveFile] {
        let folder = "mimeType = '\(DriveFile.folderType)' and trashed = false"
        let query: String
        switch location {
        case .myDrive: query = "'root' in parents and \(folder)"
        case .sharedWithMe: query = "sharedWithMe = true and \(folder)"
        case .folder(let ref):
            guard Self.isValidID(ref.id) else { throw CloudError.invalidResponse }
            query = "'\(ref.id)' in parents and \(folder)"
        }
        return try await listAll(query: query).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Subfolders and videos directly inside a folder, for the library scan.
    public func children(of folderID: String) async throws -> [DriveFile] {
        guard Self.isValidID(folderID) else { throw CloudError.invalidResponse }
        return try await listAll(query: "'\(folderID)' in parents and trashed = false and (mimeType = '\(DriveFile.folderType)' or mimeType contains 'video/')")
    }

    /// The file's thumbnail image, or nil when Drive has none.
    public func thumbnail(_ url: URL) async throws -> Data? {
        guard url.scheme == "https" else { return nil }
        let (data, response) = try await HTTP(session: session).authorized(URLRequest(url: url), token: token)
        return response.statusCode == 200 ? data : nil
    }

    /// Direct media URL for streaming and downloads.
    public static func mediaURL(for id: String) -> URL? {
        guard isValidID(id) else { return nil }
        return URL(string: "https://www.googleapis.com/drive/v3/files/\(id)?alt=media&supportsAllDrives=true")
    }

    private func listAll(query: String) async throws -> [DriveFile] {
        var files: [DriveFile] = []
        var pageToken: String?
        for _ in 0..<Self.maxPages {
            var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            var items = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "fields", value: "nextPageToken,files(\(Self.fields))"),
                URLQueryItem(name: "pageSize", value: "1000"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
            ]
            if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            components.queryItems = items
            // URLComponents leaves "+" alone, which servers read as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")

            let (data, response) = try await HTTP(session: session).authorized(URLRequest(url: components.url!), token: token)
            guard response.statusCode == 200 else {
                let message = HTTP.errorMessage(data)
                if response.statusCode == 403, CloudUploader.isScopeError(message) {
                    throw CloudError.permissionMissing(.googleDrive)
                }
                throw CloudError.http(response.statusCode, message)
            }
            let object = try HTTP.json(data)
            files += (object["files"] as? [[String: Any]] ?? []).compactMap(DriveFile.init(json:))
            pageToken = object["nextPageToken"] as? String
            if pageToken == nil { break }
        }
        return files
    }
}

/// Walks the chosen folders breadth-first, a few folders at a time, collecting videos.
enum FolderScanner {
    static let maxFolders = 5_000
    static let maxVideos = 50_000
    static let concurrency = 4

    private struct Pending: Sendable {
        let id: String
        let rootID: String
        let path: [String]
    }

    static func scan(roots: [DriveFolderRef], api: DriveAPI) async throws -> DriveIndex {
        var videos: [String: DriveVideo] = [:]
        var visited = Set<String>()
        var queue = roots.map { Pending(id: $0.id, rootID: $0.id, path: [$0.name]) }
        var truncated = false

        while !queue.isEmpty {
            try Task.checkCancellation()
            var batch: [Pending] = []
            while batch.count < concurrency, !queue.isEmpty {
                let next = queue.removeFirst()
                // Folders can appear twice (shortcuts, multiple parents); visit each once.
                if visited.insert(next.id).inserted { batch.append(next) }
            }

            let results = try await withThrowingTaskGroup(of: (Pending, [DriveFile]).self) { group in
                for folder in batch {
                    group.addTask { (folder, try await api.children(of: folder.id)) }
                }
                var collected: [(Pending, [DriveFile])] = []
                for try await result in group { collected.append(result) }
                return collected
            }

            for (folder, children) in results {
                for child in children {
                    if child.isFolder {
                        guard visited.count + queue.count < maxFolders else { truncated = true; continue }
                        queue.append(Pending(id: child.id, rootID: folder.rootID, path: folder.path + [child.name]))
                    } else if child.isVideo, videos[child.id] == nil {
                        guard videos.count < maxVideos else { truncated = true; continue }
                        videos[child.id] = DriveVideo(file: child, rootID: folder.rootID, path: folder.path)
                    }
                }
            }
        }

        let sorted = videos.values.sorted { ($0.file.modifiedTime ?? .distantPast) > ($1.file.modifiedTime ?? .distantPast) }
        return DriveIndex(roots: roots, videos: sorted, scannedAt: Date(), truncated: truncated)
    }
}
