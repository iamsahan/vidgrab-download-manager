import SwiftUI
import VidGrabCore

/// One download in the library: thumbnail, title, details or live progress, and quick actions.
struct DownloadRow: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(LibraryActions.self) private var actions
    let item: DownloadItem
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            Thumbnail(item: item, renderWidth: 160)
                .frame(width: 128, height: 72)

            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(item.title)
                HStack(spacing: 6) {
                    SiteBadge(host: item.host)
                    subtitle
                }
                if item.state == .running || item.state == .paused {
                    progress
                }
            }

            Spacer(minLength: 12)
            quickActions
                .opacity(hovering || isSelected || item.isActive ? 1 : 0.35)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .modifier(FileDrag(file: item.existingOutputFile))
    }

    @ViewBuilder private var subtitle: some View {
        switch item.state {
        case .completed:
            Text(DownloadFormatting.details(of: item)).foregroundStyle(.secondary)
        case .failed:
            Text(item.errorMessage ?? "Failed").foregroundStyle(.red).lineLimit(1).help(item.errorMessage ?? "")
        case .running where item.isUploading:
            Label(DownloadFormatting.uploadStatus(of: item), systemImage: "icloud.and.arrow.up")
                .foregroundStyle(Color.brand)
                .lineLimit(1)
        case .running:
            Text(item.isPostProcessing ? "Finishing up" : DownloadFormatting.transferred(item.progress)).foregroundStyle(.secondary)
        default:
            Text(DownloadFormatting.status(of: item)).foregroundStyle(.secondary)
        }
    }

    private var progress: some View {
        HStack(spacing: 10) {
            Group {
                if item.state == .running, item.isPostProcessing || item.displayFraction == nil {
                    ProgressView().progressViewStyle(.linear)
                } else {
                    ProgressView(value: item.displayFraction ?? 0)
                }
            }
            .tint(item.state.tint)
            .frame(maxWidth: 360)

            if item.state == .running, !item.isPostProcessing, !item.isUploading {
                Text([DownloadFormatting.speed(of: item.progress), item.progress.etaSeconds.flatMap(DownloadFormatting.duration).map { "\($0) left" }]
                    .compactMap { $0 }
                    .joined(separator: " · "))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .font(.caption)
        .monospacedDigit()
    }

    @ViewBuilder private var quickActions: some View {
        HStack(spacing: 2) {
            switch item.state {
            case .queued, .running:
                RowButton("Pause", "pause.fill") { manager.pause(item.id) }
                RowButton("Cancel", "xmark") { manager.cancel(item.id) }
            case .paused:
                RowButton("Resume", "play.fill") { manager.resume(item.id) }
                RowButton("Cancel", "xmark") { manager.cancel(item.id) }
            case .failed, .cancelled:
                RowButton("Retry", "arrow.clockwise") { manager.resume(item.id) }
                RowButton("Remove", "trash") { manager.remove(item.id) }
            case .completed:
                if let cloud = item.cloud, item.remoteURL != nil {
                    RowButton("Open in \(cloud.provider.displayName)", "arrow.up.forward.app") { actions.openRemote(item) }
                }
                if item.existingOutputFile != nil {
                    RowButton("Play", "play.fill") { actions.open(item) }
                    RowButton("Show in Finder", "folder") { actions.reveal(item) }
                } else if item.remoteURL == nil {
                    Text("File moved").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// A round icon button used for row actions.
private struct RowButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, _ symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(Circle().fill(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(hovering ? .primary : .secondary)
        .help(title)
        .accessibilityLabel(title)
        .onHover { hovering = $0 }
    }
}

/// Small capsule with the source site.
struct SiteBadge: View {
    let host: String

    var body: some View {
        if !host.isEmpty {
            Text(host)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
                .foregroundStyle(.secondary)
        }
    }
}

/// Video thumbnail with state overlays. Finished files get a real frame from Quick Look;
/// everything else shows a site-coloured placeholder.
struct Thumbnail: View {
    let item: DownloadItem
    /// Point width to render at; the view itself fills whatever frame it is given.
    let renderWidth: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Palette.gradient(for: item.host)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: item.format?.hasPrefix("bestaudio") == true ? "waveform" : "film")
                    .font(.system(size: renderWidth / 6, weight: .light))
                    .foregroundStyle(.white.opacity(0.85))
            }
            overlay
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .task(id: item.existingOutputFile) {
            guard let file = item.existingOutputFile else {
                image = nil
                return
            }
            image = await ThumbnailCache.shared.thumbnail(for: file, size: CGSize(width: renderWidth, height: renderWidth * 9 / 16), scale: scale)
        }
    }

    @ViewBuilder private var overlay: some View {
        switch item.state {
        case .running, .paused, .queued:
            ZStack {
                Color.black.opacity(0.35)
                ProgressRing(fraction: item.displayFraction, paused: item.state != .running, uploading: item.isUploading)
                    .frame(width: 30, height: 30)
            }
        case .failed:
            ZStack {
                Color.black.opacity(0.35)
                Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(.yellow)
            }
        case .completed:
            if item.cloud?.isUploaded == true {
                Image(systemName: "icloud.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(5)
                    .background(.black.opacity(0.6), in: Circle())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(5)
            }
            if let seconds = item.media?.durationSeconds {
                Text(DownloadFormatting.clock(seconds))
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(5)
            }
        case .cancelled:
            Color.black.opacity(0.45)
        }
    }
}

/// Circular progress used on thumbnails.
struct ProgressRing: View {
    let fraction: Double?
    let paused: Bool
    var uploading = false

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: 3)
            if let fraction {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: fraction)
            }
            Image(systemName: paused ? "pause.fill" : uploading ? "arrow.up" : "arrow.down")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
        }
    }
}

/// Lets a finished file be dragged out to Finder, Mail, editors and so on.
private struct FileDrag: ViewModifier {
    let file: URL?

    func body(content: Content) -> some View {
        if let file {
            content.onDrag { NSItemProvider(contentsOf: file) ?? NSItemProvider() }
        } else {
            content
        }
    }
}
