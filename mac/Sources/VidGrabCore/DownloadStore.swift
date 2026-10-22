import Foundation
import os

/// Persists the download list as JSON (0600). Saves are throttled and written atomically.
/// Request headers are never part of the model, so cookies never reach disk.
@MainActor
final class DownloadStore {
    private let url: URL
    private let log = Logger(subsystem: "dev.vidgrab.app", category: "store")
    private var pendingSave: Task<Void, Never>?
    var snapshot: () -> [DownloadItem] = { [] }

    init(url: URL) {
        self.url = url
    }

    /// Loads saved items. Anything that was mid-transfer when the app stopped comes back paused.
    func load() -> [DownloadItem] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try JSONDecoder().decode([DownloadItem].self, from: data).map { item in
                var item = item
                if item.state == .running {
                    item.state = .paused
                    item.progress.bytesPerSecond = nil
                    item.progress.etaSeconds = nil
                    item.isPostProcessing = false
                    item.cloud?.isUploading = false
                    item.cloud?.bytesPerSecond = nil
                }
                return item
            }
        } catch {
            log.error("could not read saved downloads: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func setNeedsSave() {
        guard pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.saveNow()
        }
    }

    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(snapshot()).write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
        } catch {
            log.error("could not save downloads: \(error.localizedDescription, privacy: .public)")
        }
    }
}
