import Foundation
import VidGrabProtocol

/// Answers requests relayed from the browser extension by the native messaging host.
/// Requests are validated again here; the host is not trusted to have done it.
@MainActor
public final class BridgeService {
    private let manager: DownloadManager
    private let appVersion: String

    public init(manager: DownloadManager, appVersion: String) {
        self.manager = manager
        self.appVersion = appVersion
    }

    public func handle(_ data: Data) async -> Data {
        let request: BridgeRequest
        do {
            request = try RequestValidator.decode(data)
        } catch {
            return BridgeResponse.failure(id: "", .invalidRequest, "\(error)").encoded()
        }
        return await respond(to: request).encoded()
    }

    func respond(to request: BridgeRequest) async -> BridgeResponse {
        switch request.type {
        case .ping:
            var response = BridgeResponse.success(id: request.id)
            response.app = AppInfo(
                version: appVersion,
                toolsReady: manager.toolchain != nil,
                destinations: manager.availableDestinations,
                defaultDestination: manager.defaultDestination
            )
            return response

        case .probe:
            guard let toolchain = manager.toolchain else { return toolMissing(request.id) }
            guard let media = request.media, let url = RequestValidator.webURL(media.url) else {
                return .failure(id: request.id, .invalidRequest, "missing media url")
            }
            do {
                var response = BridgeResponse.success(id: request.id)
                response.probe = try await Prober(toolchain: toolchain).probe(url: url, headers: media.headers ?? [:])
                return response
            } catch ProbeError.drmProtected {
                return .failure(id: request.id, .drmProtected, "This video is DRM protected and can't be downloaded.")
            } catch ProbeError.failed(let message) {
                return .failure(id: request.id, .probeFailed, message)
            } catch {
                return .failure(id: request.id, .probeFailed, "Could not read this video's formats.")
            }

        case .enqueue:
            guard manager.toolchain != nil else { return toolMissing(request.id) }
            guard let media = request.media, let url = RequestValidator.webURL(media.url) else {
                return .failure(id: request.id, .invalidRequest, "missing media url")
            }
            let destination = request.destination ?? manager.defaultDestination
            guard manager.availableDestinations.contains(destination) else {
                return .failure(id: request.id, .destinationUnavailable, "\(destination.displayName) isn't connected. Connect it in VidGrab Settings > Cloud.")
            }
            let id = manager.enqueue(
                url: url,
                pageURL: media.pageUrl.flatMap(RequestValidator.webURL),
                title: request.title,
                format: request.format,
                headers: media.headers ?? [:],
                destination: destination
            )
            var response = BridgeResponse.success(id: request.id)
            response.jobId = id.uuidString
            return response

        case .jobs:
            var response = BridgeResponse.success(id: request.id)
            response.jobs = (request.jobIds ?? []).map(status(of:))
            return response
        }
    }

    private func status(of jobId: String) -> JobStatus {
        guard let uuid = UUID(uuidString: jobId), let item = manager.item(uuid) else {
            return JobStatus(id: jobId, state: .missing, title: "")
        }
        let state: JobState = switch item.state {
        case .queued: .queued
        case .running: .running
        case .paused: .paused
        case .completed: .completed
        case .failed: .failed
        case .cancelled: .cancelled
        }
        let uploading = item.isUploading
        return JobStatus(
            id: jobId,
            state: state,
            title: item.title,
            fraction: item.state == .completed ? 1 : uploading ? item.cloud?.fraction : item.progress.fraction,
            bytesPerSecond: item.state == .running ? (uploading ? item.cloud?.bytesPerSecond : item.progress.bytesPerSecond) : nil,
            postProcessing: item.isPostProcessing,
            error: item.errorMessage,
            destination: item.destination,
            uploading: uploading,
            remoteUrl: item.cloud?.remoteURL?.absoluteString
        )
    }

    private func toolMissing(_ id: String) -> BridgeResponse {
        .failure(id: id, .toolMissing, "yt-dlp is not installed. Open VidGrab for setup steps.")
    }
}
