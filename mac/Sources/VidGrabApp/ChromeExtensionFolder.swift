import AppKit
import os
import VidGrabProtocol

/// The Chrome extension ships inside the app, where Chrome's folder picker can't reach. VidGrab
/// keeps a copy in Application Support, refreshed whenever the bundled version changes, and can
/// show it in Finder for dragging onto chrome://extensions. Its ID is pinned by the manifest key,
/// so the copy's location doesn't matter.
enum ChromeExtensionFolder {
    static var bundled: URL? {
        guard let url = Bundle.main.resourceURL?.appending(path: "Extension", directoryHint: .isDirectory),
              FileManager.default.fileExists(atPath: url.appending(path: "manifest.json").path(percentEncoded: false))
        else { return nil }
        return url
    }

    static var destination: URL {
        SharedPaths.supportDirectory.appending(path: "VidGrab Extension", directoryHint: .isDirectory)
    }

    /// Copies the bundled extension out if it is missing or different. Returns the copy's location.
    @discardableResult
    static func sync() -> URL? {
        guard let bundled else { return nil }
        let fm = FileManager.default
        let manifest = "manifest.json"
        let current = try? Data(contentsOf: destination.appending(path: manifest))
        let shipped = try? Data(contentsOf: bundled.appending(path: manifest))
        let unchanged = current != nil && current == shipped
            && contentsMatch(bundled.appending(path: "background.js"), destination.appending(path: "background.js"))
        if unchanged { return destination }

        do {
            try SharedPaths.ensureSupportDirectory()
            let staged = SharedPaths.supportDirectory.appending(path: ".extension-\(UUID().uuidString)", directoryHint: .isDirectory)
            try fm.copyItem(at: bundled, to: staged)
            if fm.fileExists(atPath: destination.path(percentEncoded: false)) {
                _ = try fm.replaceItemAt(destination, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: destination)
            }
            return destination
        } catch {
            Logger(subsystem: "dev.vidgrab.app", category: "extension")
                .error("could not copy the Chrome extension: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func reveal() {
        if let url = sync() {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private static func contentsMatch(_ a: URL, _ b: URL) -> Bool {
        guard let first = try? Data(contentsOf: a), let second = try? Data(contentsOf: b) else { return false }
        return first == second
    }
}
