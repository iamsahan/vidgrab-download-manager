import ServiceManagement
import SwiftUI
import VidGrabCore
import VidGrabProtocol

/// The Settings window: one tab per area.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            DownloadSettings()
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
            CloudSettingsView()
                .tabItem { Label("Cloud", systemImage: "icloud.and.arrow.up") }
            ToolSettings()
                .tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 580)
        .tint(.brand)
    }
}

/// A binding that writes one settings field through the manager.
@MainActor
func setting<Value>(_ manager: DownloadManager, _ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
    Binding(
        get: { manager.settings[keyPath: keyPath] },
        set: { value in
            var settings = manager.settings
            settings[keyPath: keyPath] = value
            manager.update(settings: settings)
        }
    )
}

// MARK: - General

private struct GeneralSettings: View {
    @Environment(DownloadManager.self) private var manager
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Notifications") {
                Toggle("Notify when downloads finish", isOn: setting(manager, \.notifyWhenFinished))
            }
            Section("Appearance") {
                Toggle("Show in menu bar", isOn: setting(manager, \.showMenuBarIcon))
                    .disabled(!manager.settings.showInDock)
                Toggle("Show in Dock", isOn: setting(manager, \.showInDock))
                    .disabled(!manager.settings.showMenuBarIcon)
                Text("VidGrab keeps one of these on so you can always reach it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Chrome extension") {
                    Button("Show Chrome Extension") { ChromeExtensionFolder.reveal() }
                        .disabled(ChromeExtensionFolder.bundled == nil)
                }
            } header: {
                Text("Browser")
            } footer: {
                Text("In Chrome, open chrome://extensions, turn on Developer mode, and drag the VidGrab Extension folder onto the page. It only needs to be added once.")
            }
            Section("Startup") {
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, enabled in setOpenAtLogin(enabled) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = "Couldn't change this: \(error.localizedDescription)"
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

// MARK: - Downloads

private struct DownloadSettings: View {
    @Environment(DownloadManager.self) private var manager

    var body: some View {
        Form {
            Section("Location") {
                LabeledContent("Save to") {
                    HStack {
                        Text(manager.settings.downloadDirectory.path(percentEncoded: false))
                            .lineLimit(1)
                            .truncationMode(.head)
                            .foregroundStyle(.secondary)
                        Button("Change…", action: chooseFolder)
                    }
                }
                Picker("File names", selection: setting(manager, \.filenameStyle)) {
                    ForEach(FilenameStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
            }
            Section {
                Stepper(
                    "Simultaneous downloads: \(manager.settings.maxConcurrentDownloads)",
                    value: setting(manager, \.maxConcurrentDownloads),
                    in: AppSettings.concurrencyRange
                )
                Picker("Speed limit per download", selection: setting(manager, \.speedLimit)) {
                    ForEach(AppSettings.speedLimitChoices, id: \.self) { limit in
                        Text(limit.map { "\(DownloadFormatting.bytes($0))/s" } ?? "Unlimited").tag(limit)
                    }
                }
            } header: {
                Text("Performance")
            } footer: {
                Text("Speed and naming changes apply to downloads that start after the change.")
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = manager.settings.downloadDirectory
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var settings = manager.settings
        settings.downloadDirectory = url
        manager.update(settings: settings)
    }
}

// MARK: - Cloud

private struct CloudSettingsView: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(CloudAccounts.self) private var accounts
    @Environment(DriveLibrary.self) private var library
    @State private var signIn = CloudSignIn()
    @State private var busy: CloudProvider?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: setting(manager, \.cloud.enabled)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Upload downloads to cloud storage")
                        Text("Send finished videos to Google Drive instead of keeping them on this Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if manager.settings.cloud.enabled {
                Section("Accounts") {
                    ForEach(CloudProvider.allCases) { provider in
                        accountRow(provider)
                    }
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Picker("Default destination", selection: Binding(
                        get: { manager.defaultDestination },
                        set: { setting(manager, \.cloud.defaultDestination).wrappedValue = $0 }
                    )) {
                        ForEach(manager.availableDestinations, id: \.self) { destination in
                            Text(destination.displayName).tag(destination)
                        }
                    }
                    Toggle("Keep a copy on this Mac after uploading", isOn: setting(manager, \.cloud.keepLocalCopy))
                } header: {
                    Text("Uploads")
                } footer: {
                    Text(manager.settings.cloud.keepLocalCopy
                        ? "Videos are saved to your download folder and also uploaded."
                        : "Videos download to this Mac first, then the local copy is deleted once the upload succeeds.")
                }

                if accounts.email(for: .googleDrive) != nil {
                    DriveLibrarySettings(signIn: signIn)
                }

                Section {
                    DisclosureGroup(CloudSettings.builtInGoogleClientID.isEmpty ? "Connection setup" : "Advanced: use your own Google client ID") {
                        GoogleClientIDField()
                    }
                } footer: {
                    Text("VidGrab signs in through Google's own page and stores access in your Keychain. For uploads it can only see files it creates, in the VidGrab folder of your Drive.")
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func accountRow(_ provider: CloudProvider) -> some View {
        let email = accounts.email(for: provider)
        let clientID = manager.settings.cloud.clientID(for: provider)
        return HStack(spacing: 12) {
            Image(systemName: "externaldrive.fill.badge.icloud")
                .font(.title2)
                .foregroundStyle(.green)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.displayName).font(.body.weight(.medium))
                Group {
                    if let email {
                        Text("Connected as \(email) · \(provider.folderDescription)")
                    } else if clientID.isEmpty {
                        Text("Add a client ID under Connection setup to connect.")
                    } else {
                        Text("Not connected")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if busy == provider {
                ProgressView().controlSize(.small)
            } else if email != nil {
                Button("Disconnect") {
                    Task {
                        await accounts.disconnect(provider)
                        library.clearLocalData()
                    }
                }
            } else {
                Button("Connect…") { connect(provider) }
                    .disabled(clientID.isEmpty || busy != nil)
            }
        }
        .padding(.vertical, 2)
    }

    private func connect(_ provider: CloudProvider) {
        busy = provider
        errorMessage = nil
        Task {
            defer { busy = nil }
            do {
                try await signIn.connect(provider, clientID: manager.settings.cloud.clientID(for: provider), accounts: accounts)
                // First connected account becomes the default, which is what people expect.
                if manager.settings.cloud.defaultDestination == .local {
                    setting(manager, \.cloud.defaultDestination).wrappedValue = provider.destination
                }
            } catch CloudSignIn.Failure.cancelled {
                // The user closed the sign-in sheet.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Google OAuth client ID entry with setup instructions.
private struct GoogleClientIDField: View {
    @Environment(DownloadManager.self) private var manager

    var body: some View {
        let value = manager.settings.cloud.googleClientID
        VStack(alignment: .leading, spacing: 6) {
            Text("Google OAuth client ID")
                .font(.callout.weight(.medium))
            TextField("1234567890-abc.apps.googleusercontent.com", text: setting(manager, \.cloud.googleClientID))
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
            if !value.isEmpty && (try? OAuthConfiguration.google(clientID: value)) == nil {
                Text(OAuthError.invalidClientID(.googleDrive).localizedDescription)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if !CloudSettings.builtInGoogleClientID.isEmpty {
                Text("Leave this empty to use VidGrab's built-in client ID.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("In Google Cloud Console, enable the Google Drive API, then create an OAuth client of type **iOS** with bundle ID `dev.vidgrab.VidGrab`.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Link("Open Google Cloud Console", destination: URL(string: "https://console.cloud.google.com/apis/credentials")!)
                .font(.caption)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Tools

private struct ToolSettings: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(ToolUpdater.self) private var updater

    var body: some View {
        Form {
            Section {
                ToolRow(name: "yt-dlp", purpose: "Finds and downloads videos", url: manager.toolchain?.ytDlp)
                ToolRow(name: "ffmpeg", purpose: "Combines video and audio into MP4", url: manager.toolchain?.ffmpeg, versionArguments: ["-version"])
                ToolRow(name: "Deno", purpose: "Solves site challenges, needed for YouTube", url: manager.toolchain?.deno)
                Button("Check Again") { manager.refreshToolchain() }
            } header: {
                Text("Download engine")
            } footer: {
                if manager.toolchain == nil {
                    Text("VidGrab couldn't find its tools. Reinstall VidGrab, or install them with `brew install yt-dlp ffmpeg deno`.")
                }
            }

            Section {
                Toggle("Keep yt-dlp up to date automatically", isOn: setting(manager, \.autoUpdateTools))
                HStack {
                    statusText
                    Spacer()
                    if updater.status.isBusy {
                        ProgressView().controlSize(.small)
                    }
                    Button("Check Now") { Task { await updater.check() } }
                        .disabled(updater.status.isBusy)
                }
                if let last = updater.lastChecked {
                    Text("Last checked \(last.formatted(.relative(presentation: .named)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Updates")
            } footer: {
                Text("New yt-dlp releases come from yt-dlp's official GitHub page and are installed only if they match the published SHA-256 checksum. ffmpeg and Deno update with VidGrab itself.")
            }

            if let notices = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "txt") {
                Section("Licenses") {
                    Button("Show Third-Party Notices") { NSWorkspace.shared.open(notices) }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var statusText: some View {
        switch updater.status {
        case .idle: Text("Not checked yet").foregroundStyle(.secondary)
        case .checking: Text("Checking for updates…")
        case .downloading(let version): Text("Installing yt-dlp \(version)…")
        case .upToDate(let version): Text("yt-dlp \(version) is up to date").foregroundStyle(.secondary)
        case .updated(let version): Label("Updated to yt-dlp \(version)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let message): Text(message).foregroundStyle(.red).lineLimit(2)
        }
    }
}

/// One bundled tool: what it does, its version, and where it comes from.
private struct ToolRow: View {
    let name: String
    let purpose: String
    let url: URL?
    var versionArguments = ["--version"]
    @State private var version: String?

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: 2) {
                Text(url == nil ? "Not found" : version ?? "…")
                    .monospacedDigit()
                    .foregroundStyle(url == nil ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                if url != nil {
                    Text(source).font(.caption).foregroundStyle(.secondary)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(purpose).font(.caption).foregroundStyle(.secondary)
            }
        }
        .help(url?.path(percentEncoded: false) ?? "")
        .task(id: url) {
            version = nil
            if let url, let line = await ToolVersion.read(url, arguments: versionArguments) {
                version = Self.shortVersion(line)
            }
        }
    }

    private var source: String {
        guard let path = url?.path(percentEncoded: false) else { return "" }
        if path.hasPrefix(AppPaths.toolsDirectory.path(percentEncoded: false)) { return "Updated by VidGrab" }
        if let resources = Bundle.main.resourcePath, path.hasPrefix(resources) { return "Built in" }
        return path.hasPrefix("/opt/homebrew") || path.hasPrefix("/usr/local") ? "Homebrew" : "System"
    }

    /// "ffmpeg version 9.0.2-https://…" and "deno 2.9.8 (stable, …)" become "9.0.2" and "2.9.8".
    static func shortVersion(_ line: String) -> String {
        let token = line.split(separator: " ").first { $0.first?.isNumber == true } ?? Substring(line)
        return String(token.prefix { $0.isNumber || $0 == "." })
    }
}
