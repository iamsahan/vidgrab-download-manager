import Foundation
import Observation
import os
import VidGrabProtocol

/// Owns the download queue: starts yt-dlp jobs up to the concurrency limit, tracks their
/// progress, uploads finished files to cloud storage when asked, and handles pause, resume,
/// cancel and persistence.
@MainActor
@Observable
public final class DownloadManager {
    public private(set) var items: [DownloadItem]
    public private(set) var settings: AppSettings
    public private(set) var toolchain: Toolchain?

    @ObservationIgnored private let store: DownloadStore
    @ObservationIgnored private let log = Logger(subsystem: "dev.vidgrab.app", category: "downloads")
    @ObservationIgnored private var processes: [UUID: ToolProcess] = [:]
    /// Request headers per job. Memory only: they can hold session cookies.
    @ObservationIgnored private var headers: [UUID: [String: String]] = [:]
    /// Why a running job is being stopped, so its exit is recorded correctly.
    @ObservationIgnored private var stopIntents: [UUID: StopIntent] = [:]
    /// Called when a job completes or fails on its own (not when paused or cancelled).
    @ObservationIgnored public var onJobFinished: (@MainActor (DownloadItem) -> Void)?
    /// Connected cloud accounts. Passed at init so uploads restored from the last session can
    /// start straight away.
    @ObservationIgnored public private(set) var cloudAccounts: CloudAccounts?
    /// Reads duration and resolution from a file. Runs before an upload, since the local copy
    /// may be deleted afterwards.
    @ObservationIgnored public var mediaInspector: (@MainActor (URL) async -> MediaSummary?)?
    @ObservationIgnored private var uploads: [UUID: Task<Void, Never>] = [:]
    /// Drive downloads fetching a fresh access token before they start.
    @ObservationIgnored private var authorizing: Set<UUID> = []
    @ObservationIgnored private var uploadSamples: [UUID: (time: Date, bytes: Int64)] = [:]
    @ObservationIgnored private let uploader: CloudUploader

    private enum StopIntent {
        case pause, cancel, remove
    }

    public init(
        stateFile: URL = AppPaths.stateFile,
        settings: AppSettings = .load(),
        toolchain: Toolchain? = .locate(),
        cloudAccounts: CloudAccounts? = nil,
        uploader: CloudUploader = CloudUploader()
    ) {
        let store = DownloadStore(url: stateFile)
        self.store = store
        self.cloudAccounts = cloudAccounts
        self.uploader = uploader
        self.settings = settings
        self.toolchain = toolchain
        self.items = store.load()
        store.snapshot = { [unowned self] in self.items }
        schedule()
    }

    // MARK: - Queries

    public var activeCount: Int {
        items.lazy.filter { $0.state == .running }.count
    }

    /// Combined progress of running jobs whose size is known, for the menu bar.
    public var overallFraction: Double? {
        let fractions = items.filter { $0.state == .running }.compactMap(\.progress.fraction)
        return fractions.isEmpty ? nil : fractions.reduce(0, +) / Double(fractions.count)
    }

    public func item(_ id: UUID) -> DownloadItem? {
        items.first { $0.id == id }
    }

    /// Where new downloads can go right now: this Mac, plus connected cloud accounts when
    /// cloud uploads are enabled.
    public var availableDestinations: [SaveDestination] {
        guard settings.cloud.enabled, let cloudAccounts else { return [.local] }
        return [.local] + cloudAccounts.connectedProviders.map(\.destination)
    }

    /// The configured default, falling back to this Mac when that account isn't available.
    public var defaultDestination: SaveDestination {
        let preferred = settings.cloud.defaultDestination
        return availableDestinations.contains(preferred) ? preferred : .local
    }

    // MARK: - Commands

    /// Adds a job. Asking again for a video that is already waiting, downloading or paused
    /// returns the existing job (resuming it if paused) instead of creating a duplicate.
    @discardableResult
    public func enqueue(
        url: URL,
        pageURL: URL? = nil,
        title: String? = nil,
        format: String? = nil,
        headers: [String: String] = [:],
        destination: SaveDestination = .local
    ) -> UUID {
        if let existing = items.first(where: {
            $0.isActive && $0.sourceURL == url && $0.format == format && $0.destination == destination
        }) {
            if !headers.isEmpty { self.headers[existing.id] = headers }
            if existing.state == .paused { resume(existing.id) }
            return existing.id
        }
        let usableTitle = title.flatMap { DirectMedia.isPlaceholderTitle($0, for: url) ? nil : $0 }
        var item = DownloadItem(
            sourceURL: url,
            pageURL: pageURL,
            title: usableTitle ?? url.host() ?? "Video",
            format: format,
            directory: settings.downloadDirectory
        )
        item.requestedTitle = usableTitle
        item.cloud = CloudProvider(destination).map { CloudUpload(provider: $0, keepLocalCopy: settings.cloud.keepLocalCopy) }
        items.insert(item, at: 0)
        if !headers.isEmpty { self.headers[item.id] = headers }
        changed()
        schedule()
        return item.id
    }

    /// Queues a Drive Library file for download to this Mac, under its Drive name.
    @discardableResult
    public func enqueueDriveFile(_ file: DriveFile) throws -> UUID {
        guard let url = DriveAPI.mediaURL(for: file.id) else { throw DriveLibraryError.outsideChosenFolders }
        if let existing = items.first(where: { $0.isActive && $0.driveFileID == file.id }) {
            if existing.state == .paused { resume(existing.id) }
            return existing.id
        }
        var item = DownloadItem(sourceURL: url, pageURL: file.webViewLink, title: file.name, format: nil, directory: settings.downloadDirectory)
        item.driveFileID = file.id
        item.fixedFilename = file.name
        item.progress.totalBytes = file.size
        items.insert(item, at: 0)
        changed()
        schedule()
        return item.id
    }

    public func pause(_ id: UUID) {
        guard let index = index(of: id) else { return }
        switch items[index].state {
        case .queued:
            items[index].state = .paused
            changed()
        case .running:
            stop(id, intent: .pause)
        default:
            break
        }
    }

    /// Resumes a paused job or retries a failed or cancelled one. yt-dlp continues from
    /// its partial files where they still exist.
    public func resume(_ id: UUID) {
        guard let index = index(of: id), [.paused, .failed, .cancelled].contains(items[index].state) else { return }
        items[index].state = .queued
        items[index].errorMessage = nil
        items[index].finishedAt = nil
        changed()
        schedule()
    }

    public func cancel(_ id: UUID) {
        guard let index = index(of: id) else { return }
        switch items[index].state {
        case .queued, .paused, .failed:
            items[index].state = .cancelled
            items[index].finishedAt = Date()
            removePartialFiles(of: items[index])
            headers[id] = nil
            changed()
        case .running:
            stop(id, intent: .cancel)
        case .completed, .cancelled:
            break
        }
    }

    /// Removes the job from the list. A running job is cancelled first; finished files stay on disk.
    public func remove(_ id: UUID) {
        guard let index = index(of: id) else { return }
        if items[index].state == .running {
            stop(id, intent: .remove)
            return
        }
        if items[index].state != .completed {
            removePartialFiles(of: items[index])
        }
        items.remove(at: index)
        headers[id] = nil
        changed()
    }

    /// Moves a finished job's file to the Trash and removes the job from the list.
    public func moveToTrash(_ id: UUID) throws {
        guard let index = index(of: id), !items[index].isActive else { return }
        if let file = items[index].outputFile, FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
        remove(id)
    }

    public func updateMedia(_ id: UUID, _ media: MediaSummary) {
        guard let index = index(of: id), items[index].media != media else { return }
        items[index].media = media
        changed()
    }

    public func pauseAll() {
        for item in items where item.state == .queued || item.state == .running {
            pause(item.id)
        }
    }

    public func resumeAll() {
        for item in items where item.state == .paused {
            resume(item.id)
        }
    }

    public func clearFinished() {
        items.removeAll { $0.state == .completed || $0.state == .cancelled }
        changed()
    }

    public func update(settings newValue: AppSettings) {
        let value = newValue.normalized()
        guard value != settings else { return }
        settings = value
        value.save()
        schedule()
    }

    public func refreshToolchain() {
        toolchain = Toolchain.locate()
        schedule()
    }

    /// Called at quit: stops running jobs (keeping partial files) and saves them as paused.
    /// Interrupted uploads start again from the local file on resume.
    public func shutdown() {
        for (id, process) in processes {
            process.stop()
            markPaused(id)
        }
        for (id, task) in uploads {
            task.cancel()
            markPaused(id)
        }
        processes.removeAll()
        uploads.removeAll()
        store.saveNow()
    }

    private func markPaused(_ id: UUID) {
        guard let index = index(of: id) else { return }
        items[index].state = .paused
        items[index].isPostProcessing = false
        items[index].cloud?.isUploading = false
        items[index].cloud?.bytesPerSecond = nil
    }

    // MARK: - Scheduling

    private func schedule() {
        guard let toolchain else { return }
        let free = settings.maxConcurrentDownloads - processes.count - authorizing.count
        guard free > 0 else { return }
        // Items are newest first; start the oldest queued jobs first. Jobs whose file is
        // already downloaded only need their upload, which doesn't use a download slot.
        let queued = items.reversed().filter { $0.state == .queued }
        for item in queued where item.needsUploadOnly {
            startUpload(item.id)
        }
        let next = queued.filter { !$0.needsUploadOnly && !authorizing.contains($0.id) }.prefix(free).map(\.id)
        for id in next {
            start(id, toolchain: toolchain)
        }
    }

    private func start(_ id: UUID, toolchain: Toolchain) {
        guard let index = index(of: id) else { return }
        // Drive downloads need a current access token. It is fetched right before starting,
        // kept in memory only, and dropped when the job ends, so a retry gets a fresh one.
        if items[index].driveFileID != nil, headers[id]?["authorization"] == nil {
            authorize(id, toolchain: toolchain)
            return
        }
        items[index].state = .running
        items[index].isPostProcessing = false
        items[index].errorMessage = nil
        let item = items[index]

        let config: URL?
        let lines: AsyncStream<String>
        let process: ToolProcess
        do {
            try FileManager.default.createDirectory(at: item.directory, withIntermediateDirectories: true)
            config = try HeaderConfig.write(headers[id] ?? [:], in: AppPaths.temporaryDirectory)
            process = ToolProcess(
                executable: toolchain.ytDlp,
                arguments: YtDlpArguments.download(
                    url: item.sourceURL, format: item.format, directory: item.directory,
                    ffmpeg: toolchain.ffmpeg, headerConfig: config,
                    outputTemplate: item.fixedFilename.map(YtDlpArguments.literalTemplate) ?? settings.filenameStyle.template,
                    rateLimit: settings.speedLimit,
                    jsRuntime: toolchain.deno,
                    title: item.fixedFilename == nil ? item.requestedTitle : nil
                ),
                environment: toolchain.environment,
                workingDirectory: AppPaths.temporaryDirectory
            )
            lines = try process.start()
        } catch {
            items[index].state = .failed
            items[index].errorMessage = "Could not start the download: \(error.localizedDescription)"
            changed()
            return
        }

        processes[id] = process
        changed()
        Task { [weak self] in
            var lastError: String?
            for await line in lines {
                guard let event = OutputParser.parse(line) else { continue }
                if case .error(let message) = event { lastError = message }
                self?.apply(event, to: id)
            }
            let status = await process.waitForExit()
            if let config { try? FileManager.default.removeItem(at: config) }
            self?.finish(id, status: status, lastError: lastError)
        }
    }

    private func apply(_ event: OutputEvent, to id: UUID) {
        guard let index = index(of: id) else { return }
        switch event {
        case .progress(let progress):
            items[index].progress = progress
            items[index].isPostProcessing = false
        case .postProcessing:
            items[index].isPostProcessing = true
        case .title(let title):
            if !DirectMedia.isPlaceholderTitle(title, for: items[index].sourceURL) { items[index].title = title }
        case .workingFile(let path):
            items[index].workingFile = URL(filePath: path)
        case .file(let path):
            items[index].outputFile = URL(filePath: path)
        case .error:
            return
        }
        changed()
    }

    private func finish(_ id: UUID, status: Int32, lastError: String?) {
        // Gone already when shutdown() ran first.
        guard processes.removeValue(forKey: id) != nil else { return }
        let intent = stopIntents.removeValue(forKey: id)
        defer {
            changed()
            schedule()
        }
        guard let index = index(of: id) else { return }

        items[index].isPostProcessing = false
        items[index].progress.bytesPerSecond = nil
        items[index].progress.etaSeconds = nil
        if items[index].driveFileID != nil { headers[id] = nil }

        switch intent {
        case .pause:
            items[index].state = .paused
        case .cancel, .remove:
            removePartialFiles(of: items[index])
            headers[id] = nil
            if intent == .remove {
                items.remove(at: index)
            } else {
                items[index].state = .cancelled
                items[index].finishedAt = Date()
            }
        case nil where status == 0:
            if items[index].progress.totalBytes == nil {
                items[index].progress.totalBytes = items[index].progress.downloadedBytes
            }
            headers[id] = nil
            if items[index].cloud != nil {
                startUpload(id)
                return
            }
            items[index].state = .completed
            items[index].finishedAt = Date()
            onJobFinished?(items[index])
        case nil:
            items[index].state = .failed
            items[index].errorMessage = lastError ?? "yt-dlp stopped with exit code \(status)"
            log.error("download failed (\(status)): \(lastError ?? "no message", privacy: .public)")
            onJobFinished?(items[index])
        }
    }

    private func stop(_ id: UUID, intent: StopIntent) {
        if let process = processes[id] {
            stopIntents[id] = intent
            process.stop()
        } else if let upload = uploads[id] {
            stopIntents[id] = intent
            upload.cancel()
        }
    }

    private func authorize(_ id: UUID, toolchain: Toolchain) {
        guard let accounts = cloudAccounts else {
            if let index = index(of: id) { fail(index, CloudError.notConnected(.googleDrive).localizedDescription) }
            return
        }
        authorizing.insert(id)
        let clientID = settings.cloud.clientID(for: .googleDrive)
        Task { [weak self] in
            let token: String
            do {
                token = try await accounts.accessToken(for: .googleDrive, clientID: clientID)
            } catch {
                guard let self else { return }
                self.authorizing.remove(id)
                if let index = self.index(of: id) { self.fail(index, error.localizedDescription) }
                self.schedule()
                return
            }
            guard let self else { return }
            self.authorizing.remove(id)
            guard let index = self.index(of: id), self.items[index].state == .queued else {
                self.schedule()
                return
            }
            self.headers[id] = ["authorization": "Bearer \(token)"]
            self.start(id, toolchain: toolchain)
        }
    }

    // MARK: - Cloud uploads

    private func startUpload(_ id: UUID) {
        guard let index = index(of: id), let cloud = items[index].cloud else { return }
        let provider = cloud.provider
        guard settings.cloud.enabled, let accounts = cloudAccounts else {
            fail(index, CloudError.disabled.localizedDescription)
            return
        }
        guard let file = items[index].outputFile, FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            fail(index, CloudError.fileMissing.localizedDescription)
            return
        }

        items[index].state = .running
        items[index].errorMessage = nil
        items[index].isPostProcessing = false
        items[index].cloud?.isUploading = true
        items[index].cloud?.uploadedBytes = 0
        items[index].cloud?.bytesPerSecond = nil
        uploadSamples[id] = nil
        changed()

        let clientID = settings.cloud.clientID(for: provider)
        let uploader = self.uploader
        let inspect = items[index].media == nil ? mediaInspector : nil
        uploads[id] = Task { [weak self] in
            if let inspect, let summary = await inspect(file) {
                self?.updateMedia(id, summary)
            }
            let result: Result<RemoteFile, Error>
            do {
                result = .success(try await uploader.upload(
                    file: file,
                    name: file.lastPathComponent,
                    to: provider,
                    token: { force in try await accounts.accessToken(for: provider, clientID: clientID, forceRefresh: force) },
                    progress: { sent, total in
                        Task { @MainActor in self?.uploadProgress(id, sent: sent, total: total) }
                    }
                ))
            } catch {
                result = .failure(error)
            }
            self?.finishUpload(id, result: result)
        }
    }

    private func uploadProgress(_ id: UUID, sent: Int64, total: Int64) {
        guard let index = index(of: id), items[index].isUploading else { return }
        let now = Date()
        if let last = uploadSamples[id], now.timeIntervalSince(last.time) > 0.2 {
            let instant = Double(sent - last.bytes) / now.timeIntervalSince(last.time)
            let previous = items[index].cloud?.bytesPerSecond ?? instant
            items[index].cloud?.bytesPerSecond = max(0, previous * 0.6 + instant * 0.4)
        }
        uploadSamples[id] = (now, sent)
        items[index].cloud?.uploadedBytes = sent
        items[index].cloud?.totalBytes = total
        changed()
    }

    private func finishUpload(_ id: UUID, result: Result<RemoteFile, Error>) {
        // Gone already when shutdown() ran first.
        guard uploads.removeValue(forKey: id) != nil else { return }
        uploadSamples[id] = nil
        let intent = stopIntents.removeValue(forKey: id)
        defer {
            changed()
            schedule()
        }
        guard let index = index(of: id) else { return }
        items[index].cloud?.isUploading = false
        items[index].cloud?.bytesPerSecond = nil

        // A stopped upload keeps the downloaded file, so it can be uploaded again later.
        switch (intent, result) {
        case (.pause, _):
            items[index].state = .paused
        case (.cancel, _):
            items[index].state = .cancelled
            items[index].finishedAt = Date()
        case (.remove, _):
            items.remove(at: index)
        case (nil, .success(let remote)):
            items[index].cloud?.remoteID = remote.id
            items[index].cloud?.remoteURL = remote.webURL
            items[index].state = .completed
            items[index].finishedAt = Date()
            if items[index].cloud?.keepLocalCopy == false, let file = items[index].outputFile {
                try? FileManager.default.removeItem(at: file)
            }
            onJobFinished?(items[index])
        case (nil, .failure(let error)):
            // A connection without file access can never upload: drop it so Settings offers
            // Connect again, and the next attempt asks for the permission properly.
            if case CloudError.permissionMissing(let missing) = error, let accounts = cloudAccounts {
                Task { await accounts.disconnect(missing) }
            }
            let provider = items[index].cloud?.provider.displayName ?? "cloud storage"
            fail(index, "Upload to \(provider) failed: \(error.localizedDescription)")
            log.error("upload failed: \(String(describing: error), privacy: .public)")
            onJobFinished?(items[index])
        }
    }

    private func fail(_ index: Int, _ message: String) {
        items[index].state = .failed
        items[index].errorMessage = message
        items[index].cloud?.isUploading = false
        changed()
    }

    // MARK: - Helpers

    private func index(of id: UUID) -> Int? {
        items.firstIndex { $0.id == id }
    }

    private func changed() {
        store.setNeedsSave()
    }

    /// Deletes yt-dlp's partial files for a job: "<name>.part", "<name>.ytdl", fragment files,
    /// and unmerged "<name>.f137.mp4" streams. The finished output file is never touched.
    private func removePartialFiles(of item: DownloadItem) {
        guard let working = item.workingFile else { return }
        let directory = working.deletingLastPathComponent()
        let stem = working.deletingPathExtension().lastPathComponent
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else { return }
        for name in names where name.hasPrefix(stem) && name != item.outputFile?.lastPathComponent {
            let rest = name.dropFirst(stem.count)
            let isPartial = name.hasSuffix(".part") || name.hasSuffix(".ytdl") || name.contains(".part-Frag")
                || rest.range(of: #"^\.f[0-9A-Za-z_-]+\.[a-z0-9]+$"#, options: .regularExpression) != nil
            if isPartial {
                try? fm.removeItem(at: directory.appending(path: name))
            }
        }
    }
}
