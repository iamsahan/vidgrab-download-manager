import AppKit
import SwiftUI
import VidGrabCore

/// Library filters shown in the sidebar.
enum LibraryFilter: String, CaseIterable, Identifiable, Hashable {
    case all, active, completed, issues

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "All Downloads"
        case .active: "Downloading"
        case .completed: "Completed"
        case .issues: "Needs Attention"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.stack"
        case .active: "arrow.down.circle"
        case .completed: "checkmark.circle"
        case .issues: "exclamationmark.triangle"
        }
    }

    func includes(_ item: DownloadItem) -> Bool {
        switch self {
        case .all: true
        case .active: item.isActive
        case .completed: item.state == .completed
        case .issues: item.state == .failed || item.state == .cancelled
        }
    }
}

/// File and item actions shared by rows, context menus and the preview panel.
@MainActor
@Observable
final class LibraryActions {
    var quickLookURL: URL?
    var trashCandidate: DownloadItem?
    var errorMessage: String?

    func open(_ item: DownloadItem) {
        if let file = item.existingOutputFile { NSWorkspace.shared.open(file) }
    }

    func reveal(_ item: DownloadItem) {
        if let file = item.existingOutputFile {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            NSWorkspace.shared.open(item.directory)
        }
    }

    func quickLook(_ item: DownloadItem) {
        quickLookURL = item.existingOutputFile
    }

    func openRemote(_ item: DownloadItem) {
        if let url = item.remoteURL { NSWorkspace.shared.open(url) }
    }

    func copyLink(_ item: DownloadItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString((item.pageURL ?? item.sourceURL).absoluteString, forType: .string)
    }

    func openSource(_ item: DownloadItem) {
        NSWorkspace.shared.open(item.pageURL ?? item.sourceURL)
    }

    func requestTrash(_ item: DownloadItem) {
        trashCandidate = item
    }

    func confirmTrash(using manager: DownloadManager) {
        guard let item = trashCandidate else { return }
        trashCandidate = nil
        do {
            try manager.moveToTrash(item.id)
        } catch {
            errorMessage = "Couldn't move “\(item.title)” to the Trash: \(error.localizedDescription)"
        }
    }
}

/// The right-click menu for a download.
struct ItemMenu: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(LibraryActions.self) private var actions
    let item: DownloadItem

    var body: some View {
        if let cloud = item.cloud, item.remoteURL != nil {
            Button("Open in \(cloud.provider.displayName)", systemImage: "arrow.up.forward.app") { actions.openRemote(item) }
            if item.existingOutputFile == nil { Divider() }
        }
        if item.existingOutputFile != nil {
            Button("Open", systemImage: "play.fill") { actions.open(item) }
            Button("Quick Look", systemImage: "eye") { actions.quickLook(item) }
            Button("Show in Finder", systemImage: "folder") { actions.reveal(item) }
            Divider()
        }
        switch item.state {
        case .queued, .running:
            Button("Pause", systemImage: "pause.fill") { manager.pause(item.id) }
            Button("Cancel", systemImage: "xmark") { manager.cancel(item.id) }
            Divider()
        case .paused:
            Button("Resume", systemImage: "play.fill") { manager.resume(item.id) }
            Button("Cancel", systemImage: "xmark") { manager.cancel(item.id) }
            Divider()
        case .failed, .cancelled:
            Button("Retry", systemImage: "arrow.clockwise") { manager.resume(item.id) }
            Divider()
        case .completed:
            EmptyView()
        }
        Button("Copy Link", systemImage: "link") { actions.copyLink(item) }
        Button("Open Website", systemImage: "safari") { actions.openSource(item) }
        Divider()
        Button("Remove from List", systemImage: "minus.circle") { manager.remove(item.id) }
        if item.existingOutputFile != nil {
            Button("Move to Trash…", systemImage: "trash", role: .destructive) { actions.requestTrash(item) }
        }
    }
}
