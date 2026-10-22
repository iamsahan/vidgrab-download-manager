import AppKit
import SwiftUI
import VidGrabCore

/// Menu bar icon: an arrow that fills while downloads run, plus the number of active jobs.
struct MenuBarLabel: View {
    let manager: DownloadManager

    var body: some View {
        let active = manager.activeCount
        HStack(spacing: 3) {
            Image(systemName: active > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
            if active > 0 {
                Text("\(active)").monospacedDigit()
            }
        }
        .accessibilityLabel(active > 0 ? "VidGrab, \(active) downloading" : "VidGrab")
    }
}

/// The panel shown from the menu bar icon: recent jobs with quick controls.
struct MenuBarView: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private static let visibleItems = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if recentItems.isEmpty {
                Text("No downloads yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 64)
            } else {
                VStack(spacing: 10) {
                    ForEach(recentItems) { item in
                        MenuBarRow(item: item)
                    }
                }
                .padding(12)
            }
            Divider()
            footer
        }
        .frame(width: 340)
    }

    /// Active jobs first, then the most recently finished ones.
    private var recentItems: [DownloadItem] {
        let active = manager.items.filter { !$0.state.isFinished }
        let finished = manager.items.filter(\.state.isFinished)
        return Array((active + finished).prefix(Self.visibleItems))
    }

    private var header: some View {
        HStack {
            Text("VidGrab").font(.headline)
            Spacer()
            if manager.activeCount > 0 {
                Text("\(manager.activeCount) downloading")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Button("Open VidGrab") {
                openWindow(id: WindowID.main)
                NSApp.activate()
            }
            Spacer()
            if manager.items.contains(where: { $0.state == .queued || $0.state == .running }) {
                iconButton("Pause All", "pause.fill") { manager.pauseAll() }
            } else if manager.items.contains(where: { $0.state == .paused }) {
                iconButton("Resume All", "play.fill") { manager.resumeAll() }
            }
            iconButton("Settings", "gearshape") {
                openSettings()
                NSApp.activate()
            }
            iconButton("Quit VidGrab", "power") { NSApp.terminate(nil) }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func iconButton(_ title: String, _ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .help(title)
            .frame(width: 26, height: 22)
    }
}

private struct MenuBarRow: View {
    @Environment(DownloadManager.self) private var manager
    let item: DownloadItem

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.state == .running {
                    if let fraction = item.displayFraction, !item.isPostProcessing {
                        ProgressView(value: fraction).controlSize(.small)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.small)
                    }
                }
                Text(DownloadFormatting.status(of: item))
                    .font(.caption)
                    .foregroundStyle(item.state == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            control
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
        }
    }

    @ViewBuilder private var control: some View {
        switch item.state {
        case .queued, .running:
            Button("Pause", systemImage: "pause.fill") { manager.pause(item.id) }.help("Pause")
        case .paused, .failed:
            Button("Resume", systemImage: "play.fill") { manager.resume(item.id) }.help("Resume")
        case .completed:
            Button("Show in Finder", systemImage: "magnifyingglass") {
                if let file = item.outputFile { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
            .help("Show in Finder")
        case .cancelled:
            EmptyView()
        }
    }
}
