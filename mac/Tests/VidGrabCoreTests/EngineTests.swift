import Foundation
import Testing
@testable import VidGrabCore

/// A fresh temporary directory per test, removed afterwards.
final class TempDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "vidgrab-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

struct HeaderConfigTests {
    @Test func writesPrivateFileWithQuotedHeaders() throws {
        let dir = try TempDirectory()
        let file = try #require(try HeaderConfig.write(["cookie": "a=1; b='x' #c", "referer": "https://e.com/"], in: dir.url))

        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text == """
        --add-header 'cookie:a=1; b='"'"'x'"'"' #c'
        --add-header 'referer:https://e.com/'

        """)
    }

    @Test func writesNothingWithoutHeaders() throws {
        let dir = try TempDirectory()
        #expect(try HeaderConfig.write([:], in: dir.url) == nil)
    }
}

struct ToolProcessTests {
    @Test func streamsStdoutAndStderrLinesAndReportsExitStatus() async throws {
        let process = ToolProcess(
            executable: URL(filePath: "/bin/sh"),
            arguments: ["-c", "printf 'one\\rtwo\\n'; echo three 1>&2; exit 3"],
            environment: ["PATH": "/usr/bin:/bin"]
        )
        var lines: [String] = []
        for await line in try process.start() {
            lines.append(line)
        }
        #expect(lines.sorted() == ["one", "three", "two"])
        #expect(await process.waitForExit() == 3)
    }

    @Test func stopInterruptsALongRunningProcess() async throws {
        let process = ToolProcess(executable: URL(filePath: "/bin/sleep"), arguments: ["30"], environment: [:])
        let lines = try process.start()
        process.stop(gracePeriod: 1)
        for await _ in lines {}
        #expect(await process.waitForExit() != 0)
    }
}

@MainActor
struct DownloadStoreTests {
    @Test func roundTripsItemsAndPausesInterruptedJobs() throws {
        let dir = try TempDirectory()
        let file = dir.url.appending(path: "downloads.json")

        var running = DownloadItem(sourceURL: URL(string: "https://e.com/a")!, pageURL: nil, title: "A", format: nil, directory: dir.url)
        running.state = .running
        running.progress.bytesPerSecond = 100
        var done = DownloadItem(sourceURL: URL(string: "https://e.com/b")!, pageURL: nil, title: "B", format: "18", directory: dir.url)
        done.state = .completed

        let store = DownloadStore(url: file)
        store.snapshot = { [running, done] }
        store.saveNow()

        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let loaded = DownloadStore(url: file).load()
        #expect(loaded.map(\.state) == [.paused, .completed])
        #expect(loaded[0].progress.bytesPerSecond == nil)
        #expect(loaded[1].format == "18")
    }
}

@MainActor
struct DownloadManagerTests {
    private func makeManager(_ dir: TempDirectory) -> DownloadManager {
        DownloadManager(stateFile: dir.url.appending(path: "state.json"), settings: AppSettings(downloadDirectory: dir.url), toolchain: nil)
    }

    @Test func reAddingAnActiveVideoReusesTheJob() throws {
        let dir = try TempDirectory()
        let manager = makeManager(dir)
        let url = URL(string: "https://example.com/watch?v=1")!
        let first = manager.enqueue(url: url, format: "137")
        manager.pause(first)

        #expect(manager.enqueue(url: url, format: "137") == first)
        #expect(manager.item(first)?.state == .queued) // resumed
        #expect(manager.enqueue(url: url, format: "18") != first) // another quality is a new job
        #expect(manager.items.count == 2)
    }

    @Test func moveToTrashRemovesFileAndJobButNeverActiveJobs() throws {
        let dir = try TempDirectory()
        let manager = makeManager(dir)
        let active = manager.enqueue(url: URL(string: "https://example.com/a")!)
        try manager.moveToTrash(active)
        #expect(manager.item(active) != nil)

        manager.cancel(active)
        try manager.moveToTrash(active)
        #expect(manager.item(active) == nil)
    }

    @Test func storesMediaSummaryAndHost() throws {
        let dir = try TempDirectory()
        let manager = makeManager(dir)
        let id = manager.enqueue(url: URL(string: "https://cdn.example.com/v.mp4")!, pageURL: URL(string: "https://www.example.com/watch"))
        manager.updateMedia(id, MediaSummary(durationSeconds: 61, width: 1920, height: 1080, videoCodec: "H.264"))
        #expect(manager.item(id)?.media?.height == 1080)
        #expect(manager.item(id)?.host == "example.com")
    }
}
