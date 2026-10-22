import AVKit
import SwiftUI
import VidGrabCore

/// Right-hand panel: plays the selected file in place and shows its details and actions.
struct PreviewPanel: View {
    let item: DownloadItem?

    var body: some View {
        if let item {
            PreviewContent(item: item)
                .id(item.id)
        } else {
            ContentUnavailableView("No Selection", systemImage: "play.rectangle", description: Text("Select a download to preview it."))
        }
    }
}

private struct PreviewContent: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(LibraryActions.self) private var actions
    let item: DownloadItem
    @State private var player: AVPlayer?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                preview
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title)
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        StatusPill(item: item)
                        SiteBadge(host: item.host)
                    }
                }

                actionButtons

                if item.state == .running || item.state == .paused {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: item.displayFraction ?? 0)
                            .tint(item.state.tint)
                        Text(DownloadFormatting.status(of: item))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                if item.state == .failed, let message = item.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }

                Divider()
                details
            }
            .padding(16)
        }
        .task(id: item.existingOutputFile) {
            player?.pause()
            guard let file = item.existingOutputFile else {
                player = nil
                return
            }
            player = AVPlayer(url: file)
            if item.media == nil, let summary = await MediaInspector.summary(of: file) {
                manager.updateMedia(item.id, summary)
            }
        }
        .onDisappear { player?.pause() }
    }

    @ViewBuilder private var preview: some View {
        if let player {
            VideoPlayer(player: player)
        } else {
            Thumbnail(item: item, renderWidth: 480)
        }
    }

    @ViewBuilder private var actionButtons: some View {
        HStack(spacing: 8) {
            switch item.state {
            case .completed where item.existingOutputFile == nil && item.remoteURL != nil:
                Button("Open in \(item.cloud?.provider.displayName ?? "Cloud")", systemImage: "arrow.up.forward.app") { actions.openRemote(item) }
                    .buttonStyle(.borderedProminent)
            case .completed where item.existingOutputFile != nil:
                Button("Open", systemImage: "play.fill") { actions.open(item) }
                    .buttonStyle(.borderedProminent)
                Button("Show in Finder", systemImage: "folder") { actions.reveal(item) }
                Button("Quick Look", systemImage: "eye") { actions.quickLook(item) }
                    .labelStyle(.iconOnly)
                    .help("Quick Look (Space)")
            case .completed:
                Text("The file was moved or deleted.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .queued, .running:
                Button("Pause", systemImage: "pause.fill") { manager.pause(item.id) }
                Button("Cancel", systemImage: "xmark") { manager.cancel(item.id) }
            case .paused:
                Button("Resume", systemImage: "play.fill") { manager.resume(item.id) }
                    .buttonStyle(.borderedProminent)
                Button("Cancel", systemImage: "xmark") { manager.cancel(item.id) }
            case .failed, .cancelled:
                Button("Retry", systemImage: "arrow.clockwise") { manager.resume(item.id) }
                    .buttonStyle(.borderedProminent)
                Button("Remove", systemImage: "minus.circle") { manager.remove(item.id) }
            }
            Spacer(minLength: 0)
            Menu("More", systemImage: "ellipsis") {
                ItemMenu(item: item)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .labelStyle(.iconOnly)
            .fixedSize()
            .help("More actions")
        }
        .controlSize(.large)
    }

    private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 9) {
            if let size = item.progress.totalBytes, size > 0 {
                row("Size", DownloadFormatting.bytes(size))
            }
            if let seconds = item.media?.durationSeconds {
                row("Duration", DownloadFormatting.clock(seconds))
            }
            if let resolution = DownloadFormatting.resolution(of: item.media) {
                row("Resolution", resolution)
            }
            if let codec = item.media?.videoCodec {
                row("Video", codec)
            }
            if let cloud = item.cloud {
                GridRow {
                    label("Saved to")
                    if let url = item.remoteURL {
                        Link("\(cloud.provider.displayName) / VidGrab", destination: url)
                    } else {
                        Text(cloud.provider.displayName + (item.isUploading ? " (uploading)" : ""))
                    }
                }
            }
            GridRow {
                label("Website")
                Link(item.host.isEmpty ? "Open" : item.host, destination: item.pageURL ?? item.sourceURL)
                    .lineLimit(1)
            }
            if let file = item.existingOutputFile {
                GridRow {
                    label("File")
                    Button(file.lastPathComponent) { actions.reveal(item) }
                        .buttonStyle(.link)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .help(file.path(percentEncoded: false))
                }
            }
            row("Added", DownloadFormatting.date(item.createdAt))
            if let finished = item.finishedAt {
                row(item.state == .completed ? "Finished" : "Ended", DownloadFormatting.date(finished))
            }
        }
        .font(.callout)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            label(title)
            Text(value).textSelection(.enabled)
        }
    }

    private func label(_ title: String) -> some View {
        Text(title)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }
}

/// Coloured capsule with the job's state.
struct StatusPill: View {
    let item: DownloadItem

    var body: some View {
        Text(DownloadFormatting.badge(of: item))
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(item.state.tint.opacity(0.15), in: Capsule())
            .foregroundStyle(item.state.tint)
    }
}
