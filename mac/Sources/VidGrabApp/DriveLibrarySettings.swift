import SwiftUI
import VidGrabCore

/// Settings > Cloud > Drive Library: the opt-in switch, read access, and chosen folders.
struct DriveLibrarySettings: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(CloudAccounts.self) private var accounts
    @Environment(DriveLibrary.self) private var library
    let signIn: CloudSignIn
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var browsing = false

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { library.isEnabled }, set: { setEnabled($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Browse and play videos from Google Drive")
                    Text("Stream videos from folders you choose, without downloading them first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(busy)

            if library.isEnabled {
                if !library.hasAccess {
                    HStack {
                        Label("Drive read access is needed.", systemImage: "lock.fill")
                            .foregroundStyle(.secondary)
                        Spacer()
                        if busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Allow Access…") { grantAccess(thenEnable: false) }
                        }
                    }
                } else {
                    if library.folders.isEmpty {
                        Text("No folders chosen yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(library.folders) { folder in
                        HStack {
                            Image(systemName: folder.id == DriveFolderRef.myDrive.id ? "externaldrive.fill" : "folder.fill")
                                .foregroundStyle(Color.brand)
                            Text(folder.name)
                            Spacer()
                            Button("Remove", systemImage: "minus.circle.fill") {
                                library.setFolders(library.folders.filter { $0 != folder })
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Stop showing this folder")
                        }
                    }
                    Button("Choose Folders…") { browsing = true }
                }
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Drive Library")
        } footer: {
            Text("Google's permission screen says VidGrab can see your Drive files. VidGrab only opens the folders you choose here, and it can't change or delete anything. For a hard boundary, connect a Google account you use only for videos.")
        }
        .sheet(isPresented: $browsing) {
            DriveFolderBrowser(initial: library.folders) { library.setFolders($0) }
                .environment(library)
        }
    }

    private func setEnabled(_ enabled: Bool) {
        errorMessage = nil
        if !enabled {
            library.setEnabled(false)
        } else if library.hasAccess {
            library.setEnabled(true)
        } else {
            grantAccess(thenEnable: true)
        }
    }

    /// Asks Google for read access on top of the existing upload access.
    private func grantAccess(thenEnable: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await signIn.connect(.googleDrive, clientID: manager.settings.cloud.clientID(for: .googleDrive), accounts: accounts, includeLibrary: true)
                if thenEnable { library.setEnabled(true) } else { library.refresh() }
            } catch CloudSignIn.Failure.cancelled {
                // Closed the sign-in sheet.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Sheet for picking library folders from My Drive and Shared with me.
struct DriveFolderBrowser: View {
    @Environment(DriveLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var path: [DriveAPI.Location] = []
    @State private var selected: [DriveFolderRef]
    @State private var folders: [DriveFile] = []
    @State private var loading = false
    @State private var errorMessage: String?
    let onSave: ([DriveFolderRef]) -> Void

    init(initial: [DriveFolderRef], onSave: @escaping ([DriveFolderRef]) -> Void) {
        _selected = State(initialValue: initial)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            Group {
                if let location = path.last {
                    folderList(location)
                } else {
                    home
                }
            }
            .frame(height: 340)
            Divider()
            footer
        }
        .frame(width: 520)
        .tint(.brand)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button("Back", systemImage: "chevron.left") { path.removeLast() }
                .labelStyle(.iconOnly)
                .disabled(path.isEmpty)
            Text(breadcrumb)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
        }
        .padding(12)
    }

    private var home: some View {
        List {
            HStack {
                selectToggle(DriveFolderRef.myDrive)
                Label("My Drive", systemImage: "externaldrive.fill")
                Spacer()
                openButton(.myDrive)
            }
            HStack {
                Label("Shared with me", systemImage: "person.2.fill")
                Spacer()
                openButton(.sharedWithMe)
            }
        }
    }

    @ViewBuilder private func folderList(_ location: DriveAPI.Location) -> some View {
        Group {
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ContentUnavailableView("Couldn't load folders", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else if folders.isEmpty {
                ContentUnavailableView("No folders here", systemImage: "folder")
            } else {
                List(folders) { folder in
                    let ref = DriveFolderRef(id: folder.id, name: folder.name)
                    HStack {
                        selectToggle(ref)
                        Label(folder.name, systemImage: "folder.fill")
                        Spacer()
                        openButton(.folder(ref))
                    }
                }
            }
        }
        .task(id: location) { await load(location) }
    }

    private var footer: some View {
        HStack {
            Text(selected.isEmpty ? "No folders selected" : "\(selected.count) selected: \(selected.map(\.name).joined(separator: ", "))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Save") {
                onSave(selected)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
    }

    private func selectToggle(_ ref: DriveFolderRef) -> some View {
        Toggle(ref.name, isOn: Binding(
            get: { selected.contains { $0.id == ref.id } },
            set: { on in
                selected.removeAll { $0.id == ref.id }
                if on { selected.append(ref) }
            }
        ))
        .labelsHidden()
        .toggleStyle(.checkbox)
    }

    private func openButton(_ location: DriveAPI.Location) -> some View {
        Button("Open", systemImage: "chevron.right") { path.append(location) }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Show subfolders")
    }

    private var breadcrumb: String {
        (["Google Drive"] + path.map { location in
            switch location {
            case .myDrive: "My Drive"
            case .sharedWithMe: "Shared with me"
            case .folder(let ref): ref.name
            }
        }).joined(separator: " / ")
    }

    private func load(_ location: DriveAPI.Location) async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            folders = try await library.browse(location)
        } catch {
            folders = []
            errorMessage = error.localizedDescription
        }
    }
}
