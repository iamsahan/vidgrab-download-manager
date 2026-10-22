import AppKit
import UserNotifications
import VidGrabCore

/// Posts "download complete / failed" notifications. Clicking one reveals the file in Finder.
/// Permission is requested the first time there is something to say, not at launch.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let pathKey = "path"

    /// UNUserNotificationCenter needs a bundle; unbundled debug runs skip notifications.
    private let center: UNUserNotificationCenter? = Bundle.main.bundleIdentifier != nil ? .current() : nil
    private var authorized: Bool?

    func activate() {
        center?.delegate = self
    }

    func notify(_ item: DownloadItem) {
        guard let center, item.state == .completed || item.state == .failed else { return }
        let content = UNMutableNotificationContent()
        if item.state == .completed {
            content.title = "Download complete"
            content.body = item.title
            if let file = item.outputFile {
                content.userInfo = [Self.pathKey: file.path(percentEncoded: false)]
            }
        } else {
            content.title = "Download failed"
            content.body = [item.title, item.errorMessage].compactMap { $0 }.joined(separator: "\n")
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: nil)

        Task {
            if authorized == nil {
                authorized = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            }
            guard authorized == true else { return }
            try? await center.add(request)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let path = response.notification.request.content.userInfo[Self.pathKey] as? String
        await MainActor.run {
            guard let path, FileManager.default.fileExists(atPath: path) else {
                NSApp.activate()
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
        }
    }
}
