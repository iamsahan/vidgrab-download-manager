import Foundation

/// Runs a tool with an explicit argument vector (never through a shell) and a minimal
/// environment, streaming stdout and stderr as lines.
public final class ToolProcess: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var exitStatus: Int32?
    private var exitWaiters: [CheckedContinuation<Int32, Never>] = []

    public init(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL? = nil) {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = workingDirectory
        process.standardInput = FileHandle.nullDevice
    }

    /// Starts the process. The returned stream finishes once both pipes reach EOF.
    public func start() throws -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream<String>.makeStream()
        let pipes = [Pipe(), Pipe()]
        process.standardOutput = pipes[0]
        process.standardError = pipes[1]

        let open = DispatchGroup()
        for pipe in pipes {
            open.enter()
            let splitter = LineSplitter { continuation.yield($0) }
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    splitter.flush()
                    open.leave()
                } else {
                    splitter.append(data)
                }
            }
        }
        open.notify(queue: .global()) { continuation.finish() }

        process.terminationHandler = { [weak self] process in
            self?.didExit(process.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            for pipe in pipes { pipe.fileHandleForReading.readabilityHandler = nil }
            continuation.finish()
            throw error
        }
        return stream
    }

    public func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let exitStatus {
                lock.unlock()
                continuation.resume(returning: exitStatus)
            } else {
                exitWaiters.append(continuation)
                lock.unlock()
            }
        }
    }

    /// Asks the tool to stop (SIGINT lets yt-dlp keep its partial files for resuming),
    /// then force-terminates it if it is still running after a grace period.
    public func stop(gracePeriod: TimeInterval = 5) {
        guard process.isRunning else { return }
        process.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + gracePeriod) { [process] in
            if process.isRunning { process.terminate() }
        }
    }

    private func didExit(_ status: Int32) {
        lock.lock()
        exitStatus = status
        let waiters = exitWaiters
        exitWaiters = []
        lock.unlock()
        for waiter in waiters { waiter.resume(returning: status) }
    }
}

/// Splits a byte stream into lines on \n or \r (yt-dlp redraws progress with \r).
/// Each instance is fed from a single pipe's serial readability handler.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let emit: (String) -> Void

    init(emit: @escaping (String) -> Void) {
        self.emit = emit
    }

    func append(_ data: Data) {
        buffer.append(data)
        while let index = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            emitLine(buffer[buffer.startIndex..<index])
            buffer.removeSubrange(buffer.startIndex...index)
        }
    }

    func flush() {
        emitLine(buffer)
        buffer.removeAll()
    }

    private func emitLine(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        emit(String(decoding: bytes, as: UTF8.self))
    }
}
