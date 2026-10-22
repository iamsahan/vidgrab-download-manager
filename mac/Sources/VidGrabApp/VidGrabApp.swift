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
    private let notifier = Notifier()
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

        // Only a bundled build has a host binary to register.
        if let host = Bundle.main.url(forAuxiliaryExecutable: "vidgrab-host") {
            let browsers = NativeHostInstaller.install(hostExecutable: host)
            log.info("browser bridge registered for: \(browsers.joined(separator: ", "), privacy: .public)")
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
