import AppKit
import AVFoundation
import QuickLookThumbnailing
import VidGrabCore

extension DownloadItem {
    /// Progress of whichever stage is running: the download, or the upload after it.
    var displayFraction: Double? {
        isUploading ? cloud?.fraction : progress.fraction
    }

    /// Link to the uploaded file in Google Drive.
    var remoteURL: URL? {
        cloud?.isUploaded == true ? cloud?.remoteURL : nil
    }

    /// The finished file, only if it is still on disk.
    var existingOutputFile: URL? {
        guard state == .completed, let file = outputFile,
              FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        else { return nil }
        return file
    }
}

/// Thumbnails for finished files, rendered locally by Quick Look and kept in memory.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 400
    }

    func thumbnail(for url: URL, size: CGSize, scale: CGFloat) async -> NSImage? {
        let key = "\(url.path(percentEncoded: false))#\(Int(size.width))" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
        let box: ImageBox? = await withCheckedContinuation { continuation in
            Self.generate(request) { continuation.resume(returning: $0) }
        }
        guard let image = box?.image else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    /// Quick Look replies on its own queue, so the callback must not be main-actor isolated.
    private nonisolated static func generate(_ request: QLThumbnailGenerator.Request, completion: @escaping @Sendable (ImageBox?) -> Void) {
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            completion(representation.map { ImageBox(image: $0.nsImage) })
        }
    }
}

/// Carries a freshly rendered image out of Quick Look's callback queue.
private struct ImageBox: @unchecked Sendable {
    let image: NSImage
}

/// Reads duration, resolution and codec from a downloaded file.
enum MediaInspector {
    static func summary(of url: URL) async -> MediaSummary? {
        let asset = AVURLAsset(url: url)
        var summary = MediaSummary()
        if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 {
            summary.durationSeconds = duration.seconds
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let oriented = CGRect(origin: .zero, size: size).applying(transform)
                summary.width = Int(abs(oriented.width).rounded())
                summary.height = Int(abs(oriented.height).rounded())
            }
            if let description = try? await track.load(.formatDescriptions).first {
                summary.videoCodec = codecName(CMFormatDescriptionGetMediaSubType(description))
            }
        }
        return summary == MediaSummary() ? nil : summary
    }

    static func codecName(_ code: FourCharCode) -> String {
        let fourCC = String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .ascii) ?? "?"
        switch fourCC {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC"
        case "av01": return "AV1"
        case "vp09": return "VP9"
        default: return fourCC.trimmingCharacters(in: .whitespaces).uppercased()
        }
    }
}

/// Reads media facts for finished downloads that don't have them yet (older items, or files
/// that finished while the app was busy). Runs one file at a time.
@MainActor
enum MediaBackfill {
    static func run(for manager: DownloadManager) async {
        let pending = manager.items.filter { $0.media == nil && $0.existingOutputFile != nil }
        for item in pending {
            guard let file = item.existingOutputFile, let summary = await MediaInspector.summary(of: file) else { continue }
            manager.updateMedia(item.id, summary)
        }
    }
}
