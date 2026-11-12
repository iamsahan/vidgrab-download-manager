import Foundation
import Testing
import VidGrabProtocol
@testable import VidGrabCore

/// Exercises the real socket server and bridge the way the native messaging host does.
@MainActor
struct BridgeIntegrationTests {
    private func withServer(_ body: (Int32, DownloadManager) async throws -> Void) async throws {
        let dir = try TempDirectory()
        // sockaddr_un paths are short, so keep the socket outside the long temp path.
        let socketPath = "/tmp/vg-\(UUID().uuidString.prefix(8)).sock"
        let manager = DownloadManager(stateFile: dir.url.appending(path: "state.json"), settings: AppSettings(downloadDirectory: dir.url), toolchain: nil)
        let bridge = BridgeService(manager: manager, appVersion: "test")
        let server = IPCServer(path: socketPath) { data in await bridge.handle(data) }
        try server.start()
        defer { server.stop() }

        let client = try UnixSocket.connect(path: socketPath)
        defer { close(client) }
        try await body(client, manager)
    }

    /// Sends one frame and reads the reply on a GCD thread. The read blocks until the server
    /// answers, and the server needs Swift's cooperative pool to answer, so blocking a pool thread
    /// here deadlocks on machines with few cores (CI runners have three).
    private func roundTrip(_ client: Int32, _ object: [String: Any]) async throws -> BridgeResponse {
        let payload = try JSONSerialization.data(withJSONObject: object)
        let reply: Data? = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result {
                    try Frame.write(payload, to: client)
                    return try Frame.read(from: client)
                })
            }
        }
        return try JSONDecoder().decode(BridgeResponse.self, from: #require(reply))
    }

    @Test func pingReportsVersionAndToolState() async throws {
        try await withServer { client, _ in
            let response = try await roundTrip(client, ["v": 1, "id": "p1", "type": "ping"])
            #expect(response.ok)
            #expect(response.id == "p1")
            #expect(response.app == AppInfo(version: "test", toolsReady: false))
        }
    }

    @Test func rejectsInvalidRequestsWithoutActing() async throws {
        try await withServer { client, manager in
            let response = try await roundTrip(client, ["v": 1, "id": "e1", "type": "enqueue", "media": ["url": "file:///etc/passwd"]])
            #expect(!response.ok)
            #expect(response.error?.code == .invalidRequest)
            #expect(manager.items.isEmpty)
        }
    }

    @Test func enqueueWithoutToolsReportsToolMissing() async throws {
        try await withServer { client, manager in
            let response = try await roundTrip(client, ["v": 1, "id": "e2", "type": "enqueue", "media": ["url": "https://example.com/v.mp4"]])
            #expect(response.error?.code == .toolMissing)
            #expect(manager.items.isEmpty)
        }
    }

    @Test func jobsReportsStateOfKnownAndRemovedJobs() async throws {
        try await withServer { client, manager in
            let known = manager.enqueue(url: URL(string: "https://example.com/v.mp4")!, title: "Clip")
            let gone = UUID()
            let response = try await roundTrip(client, ["v": 1, "id": "j", "type": "jobs", "jobIds": [known.uuidString, gone.uuidString]])
            #expect(response.ok)
            #expect(response.jobs == [
                JobStatus(id: known.uuidString, state: .queued, title: "Clip"),
                JobStatus(id: gone.uuidString, state: .missing, title: ""),
            ])
        }
    }
}
