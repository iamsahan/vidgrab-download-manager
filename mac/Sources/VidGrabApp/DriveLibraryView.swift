import SwiftUI
import VidGrabCore

enum DriveSection: Hashable {
    case all
    case continueWatching
    case folder(String)

    @MainActor
    func title(in library: DriveLibrary) -> String {
        switch self {
        case .all: "All Videos"
        case .continueWatching: "Continue Watching"
        case .folder(let id): library.folders.first { $0.id == id }?.name ?? "Folder"
        }
    }
}

enum DriveSort: String, CaseIterable, Identifiable {
    case newest, oldest, name, largest, longest

    var id: Self { self }

    var title: String {
        switch self {
        case .newest: "Newest First"
        case .oldest: "Oldest First"
        case .name: "Name"
        case .largest: "Largest First"
        case .longest: "Longest First"
        }
    }
}

/// Grid of videos from the chosen Drive folders.
struct DriveLibraryView: View {
    @Environment(DriveLibrary.self) private var library
    @Environment(\.openWindow) private var openWindow
    let section: DriveSection
    let search: String
    @AppStorage("driveSort") private var sort: DriveSort = .newest
    @State private var notice: String?

    var body: some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Picker("Sort", selection: $sort) {
                        ForEach(DriveSort.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .help("Sort videos")
                    Button("Refresh", systemImage: "arrow.clockwise") { library.refresh() }
                        .disabled(library.isScanning)
                        .help("Scan your chosen folders again")
                }
            }
            .alert("Drive Library", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("OK") {}
            } message: {
                Text(notice ?? "")
            }
    }

    @ViewBuilder private var content: some View {
        if library.folders.isEmpty {
            ContentUnavailableView {
                Label("Choose folders to show", systemImage: "folder.badge.plus")
            } description: {
                Text("Pick the Google Drive folders VidGrab should show in Settings, under Cloud.")
            } actions: {
                SettingsLink { Text("Open Settings") }
                    .buttonStyle(.borderedProminent)
            }
        } else if videos.isEmpty && library.isScanning {
            ProgressView("Scanning your Drive folders…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if videos.isEmpty {
            if !search.isEmpty {
                ContentUnavailableView.search(text: search)
            } else if section == .continueWatching {
                ContentUnavailableView("Nothing in progress", systemImage: "clock", description: Text("Videos you start watching appear here."))
            } else {
                ContentUnavailableView("No videos found", systemImage: "film", description: Text("There are no videos in this folder yet."))
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: 18)], spacing: 22) {
                    ForEach(videos) { video in
                        DriveVideoCard(video: video, position: library.position(for: video.id))
                            .onTapGesture(count: 2) { play(video) }
                            .contextMenu { menu(for: video) }
                    }
                }
                .padding(20)
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if library.isScanning {
                ProgressView().controlSize(.small)
                Text("Scanning…")
            } else if let error = library.lastError {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error).lineLimit(1).help(error)
            } else {
                Text(videos.count == 1 ? "1 video" : "\(videos.count) videos")
                if let scanned = library.scannedAt {
                    Text("· updated \(scanned.formatted(.relative(presentation: .named)))")
                }
                if library.truncated {
                    Text("· very large folders were only partly scanned")
                }
            }
            Spacer()
            Label("Read-only", systemImage: "lock.fill")
                .help("VidGrab can't change or delete anything in your Drive.")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder private func menu(for video: DriveVideo) -> some View {
        Button("Play", systemImage: "play.fill") { play(video) }
        Button("Download to Mac", systemImage: "arrow.down.circle") {
            do {
                try library.download(video.id)
                notice = "“\(video.file.name)” was added to your downloads."
            } catch {
                notice = error.localizedDescription
            }
        }
        if let link = video.file.webViewLink {
            Divider()
            Button("Open in Google Drive", systemImage: "arrow.up.forward.app") { NSWorkspace.shared.open(link) }
            Button("Copy Link", systemImage: "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.absoluteString, forType: .string)
            }
        }
    }

    private func play(_ video: DriveVideo) {
        openWindow(id: WindowID.drivePlayer, value: video.id)
    }

    private var videos: [DriveVideo] {
        var list: [DriveVideo]
        switch section {
        case .all: list = library.videos
        case .continueWatching: list = library.continueWatching
        case .folder(let id): list = library.videos.filter { $0.rootID == id }
        }
        let query = search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            list = list.filter { $0.file.name.localizedCaseInsensitiveContains(query) || $0.path.joined(separator: " ").localizedCaseInsensitiveContains(query) }
        }
        switch sort {
        case .newest: return list.sorted { ($0.file.modifiedTime ?? .distantPast) > ($1.file.modifiedTime ?? .distantPast) }
        case .oldest: return list.sorted { ($0.file.modifiedTime ?? .distantPast) < ($1.file.modifiedTime ?? .distantPast) }
        case .name: return list.sorted { $0.file.name.localizedStandardCompare($1.file.name) == .orderedAscending }
        case .largest: return list.sorted { ($0.file.size ?? 0) > ($1.file.size ?? 0) }
        case .longest: return list.sorted { ($0.file.durationSeconds ?? 0) > ($1.file.durationSeconds ?? 0) }
        }
    }
}

/// One video in the grid: thumbnail with duration and watched progress, name, folder and details.
private struct DriveVideoCard: View {
    @Environment(DriveLibrary.self) private var library
    let video: DriveVideo
    let position: Double?
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Palette.gradient(for: video.path.last ?? video.file.name)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "film")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.white.opacity(0.85))
                }
                if hovering {
                    Color.black.opacity(0.3)
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.white)
                        .shadow(radius: 6)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(alignment: .bottomTrailing) {
                if let seconds = video.file.durationSeconds {
                    Text(DownloadFormatting.clock(seconds))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)
                        .padding(6)
                }
            }
            .overlay(alignment: .bottom) {
                if let position, let duration = video.file.durationSeconds, duration > 0 {
                    GeometryReader { geometry in
                        Rectangle()
                            .fill(Color.brand)
                            .frame(width: geometry.size.width * min(1, position / duration), height: 3)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.08)))
            .shadow(color: .black.opacity(hovering ? 0.3 : 0.12), radius: hovering ? 10 : 4, y: 3)
            .scaleEffect(hovering ? 1.015 : 1)
            .animation(.easeOut(duration: 0.15), value: hovering)

            VStack(alignment: .leading, spacing: 3) {
                Text(video.file.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                    .help(video.file.name)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help("Double-click to play")
        .task(id: video.id) {
            if let data = await library.thumbnail(for: video) {
                image = NSImage(data: data)
            }
        }
    }

    private var details: String {
        var parts = [video.path.joined(separator: " / ")]
        if let height = video.file.height, let width = video.file.width {
            parts.append(DownloadFormatting.quality(of: MediaSummary(width: width, height: height)) ?? "")
        }
        if let size = video.file.size { parts.append(DownloadFormatting.bytes(size)) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
