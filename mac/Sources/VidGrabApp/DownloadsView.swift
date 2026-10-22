import QuickLook
import SwiftUI
import VidGrabCore
import VidGrabProtocol

/// What the sidebar has selected: a downloads filter or a Drive Library section.
enum SidebarItem: Hashable {
    case downloads(LibraryFilter)
    case drive(DriveSection)
}

/// Main window: sidebar, the download library or Drive Library, and a preview panel.
struct DownloadsView: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(DriveLibrary.self) private var drive
    @State private var actions = LibraryActions()
    @State private var sidebar: SidebarItem = .downloads(.all)
    @State private var selection: DownloadItem.ID?
    @State private var search = ""
    @State private var showingAddLink = false
    @State private var showingPreview = true

    var body: some View {
        @Bindable var actions = actions

        NavigationSplitView {
            Sidebar(selection: $sidebar)
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            switch sidebar {
            case .downloads(let filter):
                DownloadList(items: visibleItems(filter), filter: filter, isSearching: !search.isEmpty, selection: $selection) {
                    showingAddLink = true
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if manager.toolchain == nil { ToolsMissingBanner() }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    StatusBar(visibleCount: visibleItems(filter).count)
                }
                .inspector(isPresented: $showingPreview) {
                    PreviewPanel(item: selection.flatMap(manager.item))
                        .inspectorColumnWidth(min: 280, ideal: 340, max: 460)
                }
                .toolbar { toolbar }
            case .drive(let section):
                DriveLibraryView(section: section, search: search)
            }
        }
        .navigationTitle(title)
        .searchable(text: $search, placement: .toolbar, prompt: isDrive ? "Search Drive videos" : "Search downloads")
        .onChange(of: drive.isAvailable) { _, available in
            if !available, case .drive = sidebar { sidebar = .downloads(.all) }
        }
        .sheet(isPresented: $showingAddLink) { AddLinkSheet() }
        .quickLookPreview($actions.quickLookURL)
        .confirmationDialog(
            "Move “\(actions.trashCandidate?.title ?? "")” to the Trash?",
            isPresented: Binding(get: { actions.trashCandidate != nil }, set: { if !$0 { actions.trashCandidate = nil } }),
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) { actions.confirmTrash(using: manager) }
        } message: {
            Text("The file is moved to the Trash and removed from VidGrab.")
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { actions.errorMessage != nil }, set: { if !$0 { actions.errorMessage = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(actions.errorMessage ?? "")
        }
        .environment(actions)
        .tint(.brand)
        .frame(minWidth: 860, minHeight: 520)
    }

    private var isDrive: Bool {
        if case .drive = sidebar { return true }
        return false
    }

    private var title: String {
        switch sidebar {
        case .downloads(let filter): filter.title
        case .drive(let section): section.title(in: drive)
        }
    }

    private func visibleItems(_ filter: LibraryFilter) -> [DownloadItem] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return manager.items.filter { item in
            filter.includes(item)
                && (query.isEmpty || item.title.localizedCaseInsensitiveContains(query) || item.host.localizedCaseInsensitiveContains(query))
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Add Link", systemImage: "plus") { showingAddLink = true }
                .keyboardShortcut("n")
                .help("Download a video from a link (⌘N)")

            if manager.items.contains(where: { $0.state == .queued || $0.state == .running }) {
                Button("Pause All", systemImage: "pause.fill") { manager.pauseAll() }
                    .help("Pause all downloads")
            } else {
                Button("Resume All", systemImage: "play.fill") { manager.resumeAll() }
                    .help("Resume paused downloads")
                    .disabled(!manager.items.contains { $0.state == .paused })
            }

            Menu("More", systemImage: "ellipsis.circle") {
                Button("Clear Finished") { manager.clearFinished() }
                    .disabled(!manager.items.contains { $0.state == .completed || $0.state == .cancelled })
                Button("Open Download Folder") { NSWorkspace.shared.open(manager.settings.downloadDirectory) }
            }
            .help("More actions")

            Button(showingPreview ? "Hide Preview" : "Show Preview", systemImage: "sidebar.right") {
                showingPreview.toggle()
            }
            .help("Show or hide the preview panel")
        }
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(DriveLibrary.self) private var drive
    @Binding var selection: SidebarItem

    var body: some View {
        List(selection: Binding<SidebarItem?>(get: { selection }, set: { if let value = $0 { selection = value } })) {
            Section("Library") {
                ForEach(LibraryFilter.allCases) { item in
                    Label(item.title, systemImage: item.symbol)
                        .badge(manager.items.lazy.filter(item.includes).count)
                        .tag(SidebarItem.downloads(item))
                }
            }
            if drive.isAvailable {
                Section("Google Drive") {
                    Label("All Videos", systemImage: "play.rectangle.on.rectangle")
                        .badge(drive.videos.count)
                        .tag(SidebarItem.drive(.all))
                    if !drive.continueWatching.isEmpty {
                        Label("Continue Watching", systemImage: "clock.arrow.circlepath")
                            .badge(drive.continueWatching.count)
                            .tag(SidebarItem.drive(.continueWatching))
                    }
                    ForEach(drive.folders) { folder in
                        Label(folder.name, systemImage: "folder")
                            .badge(drive.videos.lazy.filter { $0.rootID == folder.id }.count)
                            .tag(SidebarItem.drive(.folder(folder.id)))
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { StorageFooter() }
    }
}

/// The download folder and its free space; click to open the folder.
private struct StorageFooter: View {
    @Environment(DownloadManager.self) private var manager
    @State private var freeBytes: Int64?

    var body: some View {
        let directory = manager.settings.downloadDirectory
        Button {
            NSWorkspace.shared.open(directory)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.title3)
                    .foregroundStyle(Color.brand)
                VStack(alignment: .leading, spacing: 1) {
                    Text(directory.lastPathComponent)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if let freeBytes {
                        Text("\(DownloadFormatting.bytes(freeBytes)) available")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(directory.path(percentEncoded: false))")
        .padding(10)
        .task(id: directory) {
            while !Task.isCancelled {
                let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                freeBytes = values?.volumeAvailableCapacityForImportantUsage
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

// MARK: - List

private struct DownloadList: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(LibraryActions.self) private var actions
    let items: [DownloadItem]
    let filter: LibraryFilter
    let isSearching: Bool
    @Binding var selection: DownloadItem.ID?
    let addLink: () -> Void

    var body: some View {
        if items.isEmpty {
            emptyState
        } else {
            List(selection: $selection) {
                ForEach(items) { item in
                    DownloadRow(item: item, isSelected: selection == item.id)
                        .tag(item.id)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: DownloadItem.ID.self) { ids in
                if let id = ids.first, let item = manager.item(id) { ItemMenu(item: item) }
            } primaryAction: { ids in
                if let id = ids.first, let item = manager.item(id) { actions.open(item) }
            }
            .onKeyPress(.space) {
                guard let id = selection, let item = manager.item(id), item.existingOutputFile != nil else { return .ignored }
                actions.quickLook(item)
                return .handled
            }
            .onDeleteCommand {
                if let id = selection { manager.remove(id) }
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if isSearching {
            ContentUnavailableView.search
        } else {
            switch filter {
            case .all:
                ContentUnavailableView {
                    Label("No downloads yet", systemImage: "arrow.down.circle")
                } description: {
                    Text("Hover any video in Chrome and click Download, or paste a link here.")
                } actions: {
                    Button("Add Link", action: addLink)
                        .buttonStyle(.borderedProminent)
                }
            case .active:
                ContentUnavailableView("Nothing downloading", systemImage: "arrow.down.circle", description: Text("Active and paused downloads appear here."))
            case .completed:
                ContentUnavailableView("No finished downloads", systemImage: "checkmark.circle", description: Text("Finished videos appear here, ready to play."))
            case .issues:
                ContentUnavailableView("All good", systemImage: "checkmark.seal", description: Text("Failed or cancelled downloads appear here."))
            }
        }
    }
}

/// Item count on the left, live transfer speed on the right.
private struct StatusBar: View {
    @Environment(DownloadManager.self) private var manager
    let visibleCount: Int

    var body: some View {
        let running = manager.items.filter { $0.state == .running }
        let speed = running.compactMap(\.progress.bytesPerSecond).reduce(0, +)
        HStack(spacing: 12) {
            Text(visibleCount == 1 ? "1 item" : "\(visibleCount) items")
            Spacer()
            if !running.isEmpty {
                Label {
                    Text(speed > 0 ? "\(DownloadFormatting.bytes(Int64(speed)))/s · \(running.count) downloading" : "\(running.count) downloading")
                } icon: {
                    Image(systemName: "arrow.down")
                }
                .foregroundStyle(Color.brand)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

// MARK: - Banners and sheets

struct ToolsMissingBanner: View {
    @Environment(DownloadManager.self) private var manager

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "wrench.and.screwdriver.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Finish setting up VidGrab").font(.headline)
                Text("Run `brew install yt-dlp` in Terminal, then click Check Again.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            Button("Check Again") { manager.refreshToolchain() }
        }
        .padding(12)
        .background(.orange.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct AddLinkSheet: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var destination: SaveDestination?
    @FocusState private var focused: Bool

    private var url: URL? {
        RequestValidator.webURL(link.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "link.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(Color.brand)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add a link").font(.title3.weight(.semibold))
                    Text("Paste a video page or a direct video link.")
                        .foregroundStyle(.secondary)
                }
            }
            TextField("https://", text: $link)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($focused)
                .onSubmit(add)
            if manager.availableDestinations.count > 1 {
                Picker("Save to", selection: Binding(get: { destination ?? manager.defaultDestination }, set: { destination = $0 })) {
                    ForEach(manager.availableDestinations, id: \.self) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
            }
            Text("VidGrab downloads the best available quality. Press ⌘V to paste.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Download", action: add)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(url == nil)
            }
        }
        .padding(22)
        .frame(width: 480)
        .tint(.brand)
        .onAppear { focused = true }
    }

    private func add() {
        guard let url else { return }
        manager.enqueue(url: url, destination: destination ?? manager.defaultDestination)
        dismiss()
    }
}
