import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// An inclusive byte range for an HTTP Range header.
public struct ByteRange: Equatable, Sendable {
    public let start: Int64
    public let end: Int64

    public var header: String { "bytes=\(start)-\(end)" }

    /// The range AVPlayer asked for, clamped to the file. Nil when it lies outside the file.
    public static func requested(offset: Int64, length: Int, toEnd: Bool, size: Int64) -> ByteRange? {
        guard size > 0, offset >= 0, offset < size else { return nil }
        let end = toEnd ? size - 1 : min(size - 1, offset + Int64(max(length, 0)) - 1)
        guard end >= offset else { return nil }
        return ByteRange(start: offset, end: end)
    }
}

/// Streams one Drive file to AVPlayer. The asset uses a private "vgdrive://" URL so AVFoundation
/// asks this delegate for bytes; each request becomes an authorized ranged GET whose data is
/// handed to the player as it arrives. Nothing is written to disk. Seeking cancels the old
/// request and starts a new one at the new offset.
///
/// All state is confined to `queue`, which is both the resource loader's and URLSession's
/// delegate queue.
public final class DriveStreamer: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    public static let scheme = "vgdrive"

    private let fileID: String
    private let mediaURL: URL
    private let size: Int64
    private let contentType: String
    private let token: CloudUploader.TokenProvider
    private let queue = DispatchQueue(label: "dev.vidgrab.drive-stream")
    private var session: URLSession!
    private var active: [Int: Pending] = [:]

    private struct Pending {
        let request: AVAssetResourceLoadingRequest
        let task: URLSessionDataTask
        let range: ByteRange
        let retried: Bool
    }

    /// Carries AVFoundation objects (not Sendable) through the token fetch back onto `queue`.
    private struct Box<T>: @unchecked Sendable {
        let value: T
    }

    public init(fileID: String, size: Int64, mimeType: String, token: @escaping CloudUploader.TokenProvider, configuration: URLSessionConfiguration = .default) throws {
        guard let url = DriveAPI.mediaURL(for: fileID), size > 0 else { throw DriveLibraryError.unplayable }
        self.fileID = fileID
        self.mediaURL = url
        self.size = size
        self.contentType = UTType(mimeType: mimeType)?.identifier ?? UTType.mpeg4Movie.identifier
        self.token = token
        super.init()
        let operations = OperationQueue()
        operations.underlyingQueue = queue
        operations.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: operations)
    }

    /// The asset to play. The resource loader holds its delegate weakly, so keep this streamer
    /// alive for as long as the asset plays.
    public func makeAsset() -> AVURLAsset {
        let asset = AVURLAsset(url: URL(string: "\(Self.scheme)://drive/\(fileID)")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    /// Cancels all transfers. Call when the player closes.
    public func invalidate() {
        session.invalidateAndCancel()
    }

    // MARK: - AVAssetResourceLoaderDelegate

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = size
            info.isByteRangeAccessSupported = true
        }
        guard let data = loadingRequest.dataRequest,
              let range = ByteRange.requested(offset: data.requestedOffset, length: data.requestedLength, toEnd: data.requestsAllDataToEndOfResource, size: size)
        else {
            loadingRequest.finishLoading()
            return true
        }
        fetch(range, for: loadingRequest, retried: false)
        return true
    }

    public func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        for (id, pending) in active where pending.request === loadingRequest {
            pending.task.cancel()
            active[id] = nil
        }
    }

    private func fetch(_ range: ByteRange, for loadingRequest: AVAssetResourceLoadingRequest, retried: Bool) {
        let box = Box(value: loadingRequest)
        let token = self.token
        Task {
            do {
                let bearer = try await token(retried)
                queue.async { [self] in
                    let loadingRequest = box.value
                    guard !loadingRequest.isCancelled, !loadingRequest.isFinished else { return }
                    var request = URLRequest(url: mediaURL)
                    request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
                    request.setValue(range.header, forHTTPHeaderField: "Range")
                    let task = session.dataTask(with: request)
                    active[task.taskIdentifier] = Pending(request: loadingRequest, task: task, range: range, retried: retried)
                    task.resume()
                }
            } catch {
                queue.async { box.value.finishLoading(with: error) }
            }
        }
    }

    // MARK: - URLSessionDataDelegate

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let pending = active[dataTask.taskIdentifier], let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        switch http.statusCode {
        case 206:
            completionHandler(.allow)
        case 200 where pending.range.start == 0:
            // Whole-file answer to a request that starts at zero: the bytes line up.
            completionHandler(.allow)
        case 401 where !pending.retried:
            // Expired token: fetch a fresh one and continue from where this request was.
            active[dataTask.taskIdentifier] = nil
            completionHandler(.cancel)
            let resumeAt = pending.request.dataRequest?.currentOffset ?? pending.range.start
            if let range = ByteRange.requested(offset: resumeAt, length: Int(pending.range.end - resumeAt + 1), toEnd: false, size: size) {
                fetch(range, for: pending.request, retried: true)
            }
        default:
            active[dataTask.taskIdentifier] = nil
            completionHandler(.cancel)
            pending.request.finishLoading(with: CloudError.http(http.statusCode, "Google Drive refused the stream"))
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        active[dataTask.taskIdentifier]?.request.dataRequest?.respond(with: data)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let pending = active.removeValue(forKey: task.taskIdentifier) else { return }
        if let error {
            if (error as? URLError)?.code != .cancelled { pending.request.finishLoading(with: error) }
        } else {
            pending.request.finishLoading()
        }
    }
}
