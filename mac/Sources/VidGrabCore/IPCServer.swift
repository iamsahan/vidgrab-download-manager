import Foundation
import os
import VidGrabProtocol

/// Serves the native messaging host over the private Unix socket. Each connection gets a
/// dedicated reader thread; requests are handled concurrently and replies are written on a
/// per-connection serial queue. Connections from other users are refused.
public final class IPCServer: @unchecked Sendable {
    public typealias Handler = @Sendable (Data) async -> Data

    private let path: String
    private let handler: Handler
    private let log = Logger(subsystem: "dev.vidgrab.app", category: "ipc")
    private let lock = NSLock()
    private var listener: Int32 = -1

    public init(path: String = SharedPaths.socketPath, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    public func start() throws {
        try SharedPaths.ensureSupportDirectory()
        let fd = try UnixSocket.listen(path: path)
        lock.withLock { listener = fd }
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "dev.vidgrab.ipc.accept"
        thread.start()
    }

    public func stop() {
        let fd = lock.withLock {
            defer { listener = -1 }
            return listener
        }
        guard fd >= 0 else { return }
        close(fd)
        unlink(path)
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client: Int32
            do {
                client = try UnixSocket.accept(fd)
            } catch {
                return // listener closed
            }
            guard UnixSocket.peerUID(client) == getuid() else {
                log.error("refused IPC connection from another user")
                close(client)
                continue
            }
            let thread = Thread { [handler, log] in Self.serve(client, handler: handler, log: log) }
            thread.name = "dev.vidgrab.ipc.client"
            thread.start()
        }
    }

    private static func serve(_ fd: Int32, handler: @escaping Handler, log: Logger) {
        let writes = DispatchQueue(label: "dev.vidgrab.ipc.write")
        let inFlight = DispatchGroup()
        while true {
            let frame: Data?
            do {
                frame = try Frame.read(from: fd)
            } catch {
                log.error("dropping IPC connection: \(String(describing: error), privacy: .public)")
                break
            }
            guard let frame else { break }
            inFlight.enter()
            Task {
                let reply = await handler(frame)
                writes.async {
                    try? Frame.write(reply, to: fd)
                    inFlight.leave()
                }
            }
        }
        // Let pending replies finish before the descriptor is closed and possibly reused.
        inFlight.wait()
        close(fd)
    }
}
