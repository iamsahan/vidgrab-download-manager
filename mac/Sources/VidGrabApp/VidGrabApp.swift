import AppKit
import os
import SwiftUI
import VidGrabCore

@main
struct VidGrabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("VidGrab", id: WindowID.main) {
            DownloadsView()
                .environment(appDelegate.manager)
                .environment(appDelegate.driveLibrary)
        }
        .defaultSize(width: 1180, height: 720)
        .windowToolbarStyle(.unified)

        MenuBarExtra(isInserted: menuBarBinding) {
            MenuBarView()
                .environment(appDelegate.manager)
        } label: {
            MenuBarLabel(manager: appDelegate.manager)
        }
        .menuBarExtraStyle(.window)

        WindowGroup("Player", id: WindowID.drivePlayer, for: String.self) { $fileID in
            if let fileID {
                DrivePlayerView(fileID: fileID)
                    .environment(appDelegate.driveLibrary)
            }
        }
        .defaultSize(width: 1100, height: 640)

        Settings {
            SettingsView()
                .environment(appDelegate.manager)
                .environment(appDelegate.cloudAccounts)
                .environment(appDelegate.driveLibrary)
                .environment(appDelegate.updater)
        }
    }

    private var menuBarBinding: Binding<Bool> {
        let manager = appDelegate.manager
        return Binding(
            get: { manager.settings.showMenuBarIcon },
            set: { shown in
                var settings = manager.settings
                settings.showMenuBarIcon = shown
                manager.update(settings: settings)
            }
        )
    }
}

enum WindowID {
    static let main = "main"
    static let drivePlayer = "drive-player"
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let manager: DownloadManager
    let cloudAccounts: CloudAccounts
    let driveLibrary: DriveLibrary
    let updater = ToolUpdater()
    private let notifier = Notifier()
    private var updateTimer: Timer?
    private var server: IPCServer?
    private let log = Logger(subsystem: "dev.vidgrab.app", category: "lifecycle")

    override init() {
        do {
            try AppPaths.prepare()
        } catch {
            Logger(subsystem: "dev.vidgrab.app", category: "lifecycle")
                .error("could not prepare support directory: \(error.localizedDescription, privacy: .public)")
        }
        cloudAccounts = CloudAccounts()
        manager = DownloadManager(cloudAccounts: cloudAccounts)
        driveLibrary = DriveLibrary(manager: manager, accounts: cloudAccounts)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        notifier.activate()
        manager.mediaInspector = { url in await MediaInspector.summary(of: url) }
        manager.onJobFinished = { [notifier, manager] item in
            if manager.settings.notifyWhenFinished { notifier.notify(item) }
            Task { await MediaBackfill.run(for: manager) }
        }
        Task { [manager] in await MediaBackfill.run(for: manager) }
        driveLibrary.refresh()
        startToolUpdates()
        ChromeExtensionFolder.sync()
        applyDockPolicy()
        observeDockSetting()

        let bridge = BridgeService(manager: manager, appVersion: Self.version)
        let server = IPCServer { data in await bridge.handle(data) }
        do {
            try server.start()
            self.server = server
        } catch {
            log.error("IPC server failed to start: \(String(describing: error), privacy: .public)")
        }

        // Only a bundled build has a host binary to register. An app opened straight from the disk
        // image runs from a temporary path, so registering it would break once the image closes.
        if isRunningFromDiskImage {
            DispatchQueue.main.async { Self.showMoveToApplications() }
        } else if let host = Bundle.main.url(forAuxiliaryExecutable: "vidgrab-host") {
            let browsers = NativeHostInstaller.install(hostExecutable: host)
            log.info("browser bridge registered for: \(browsers.joined(separator: ", "), privacy: .public)")
        }
    }

    /// macOS runs apps opened from a downloaded disk image from a randomised read-only path.
    private var isRunningFromDiskImage: Bool {
        let path = Bundle.main.bundlePath
        return path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/")
    }

    private static func showMoveToApplications() {
        let alert = NSAlert()
        alert.messageText = "Move VidGrab to Applications"
        alert.informativeText = "VidGrab is running from the disk image. Drag it into the Applications folder and open it from there, so the Chrome extension can connect to it."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Checks for a new yt-dlp at launch and every few hours; the updater itself only goes to the
    /// network once a day.
    private func startToolUpdates() {
        updater.currentVersion = { [manager] in
            guard let ytDlp = manager.toolchain?.ytDlp else { return nil }
            return await ToolVersion.read(ytDlp)
        }
        updater.onInstalled = { [manager] in manager.refreshToolchain() }
        updater.checkIfDue(enabled: manager.settings.autoUpdateTools)
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.updater.checkIfDue(enabled: self.manager.settings.autoUpdateTools)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        manager.shutdown()
        server?.stop()
    }

    /// Keep running with no window open so the browser extension can still hand over downloads.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func applyDockPolicy() {
        let policy: NSApplication.ActivationPolicy = manager.settings.showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
    }

    private func observeDockSetting() {
        withObservationTracking {
            _ = manager.settings.showInDock
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.applyDockPolicy()
                self?.observeDockSetting()
            }
        }
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
}
