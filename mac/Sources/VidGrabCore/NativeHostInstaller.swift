import Foundation
import os
import VidGrabProtocol

/// Registers the bundled native messaging host with every installed Chromium-based browser.
/// Only the VidGrab extension may connect; the browser enforces `allowed_origins`.
public enum NativeHostInstaller {
    /// Derived from the public key in extension/public-key.txt, so it is the same on every machine.
    public static let extensionIDs = ["adnclpdhjpbeoaddpfmgbegjokmkccgl"]

    /// Browser profile roots under ~/Library/Application Support.
    static let browserRoots = [
        "Google/Chrome",
        "Google/Chrome Beta",
        "Google/Chrome Canary",
        "Chromium",
        "BraveSoftware/Brave-Browser",
        "Microsoft Edge",
        "Vivaldi",
        "Arc/User Data",
    ]

    private static let log = Logger(subsystem: "dev.vidgrab.app", category: "install")

    /// Writes or refreshes the host manifest for each installed browser. Returns the browsers updated.
    @discardableResult
    public static func install(hostExecutable: URL) -> [String] {
        let fm = FileManager.default
        let support = fm.homeDirectoryForCurrentUser.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        guard let manifest = manifest(hostExecutable: hostExecutable) else { return [] }

        var installed: [String] = []
        for root in browserRoots {
            let browser = support.appending(path: root, directoryHint: .isDirectory)
            guard fm.fileExists(atPath: browser.path(percentEncoded: false)) else { continue }
            let file = browser.appending(path: "NativeMessagingHosts/\(BridgeProtocol.hostName).json")
            if (try? Data(contentsOf: file)) == manifest {
                installed.append(root)
                continue
            }
            do {
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manifest.write(to: file, options: [.atomic])
                installed.append(root)
            } catch {
                log.error("could not register host for \(root, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return installed
    }

    static func manifest(hostExecutable: URL) -> Data? {
        let object: [String: Any] = [
            "name": BridgeProtocol.hostName,
            "description": "VidGrab download manager",
            "path": hostExecutable.path(percentEncoded: false),
            "type": "stdio",
            "allowed_origins": extensionIDs.map { "chrome-extension://\($0)/" },
        ]
        return try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
