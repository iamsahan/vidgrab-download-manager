import Foundation
import os
import VidGrabProtocol

// Native messaging host. Chrome starts one per extension connection and speaks framed JSON
// over stdin/stdout. Each request is validated here, re-encoded (so only known fields pass),
// and relayed to the VidGrab app's private socket. Nothing but protocol frames may ever be
// written to stdout, so all diagnostics go to the unified log.

let log = Logger(subsystem: "dev.vidgrab.host", category: "relay")

/// Holds the connection to the app, launching the app on demand.
struct AppConnection {
    private var socket: Int32 = -1
    private var launched = false

    mutating func send(_ payload: Data) throws -> Data {
        var lastError: Error = Frame.FrameError.truncated
        for _ in 0..<2 {
            do {
                if socket < 0 { socket = try connect() }
                try Frame.write(payload, to: socket)
                guard let reply = try Frame.read(from: socket) else { throw Frame.FrameError.truncated }
                return reply
            } catch {
                lastError = error
                close(socket)
                socket = -1
            }
        }
        throw lastError
    }

    private mutating func connect() throws -> Int32 {
        if let fd = try? UnixSocket.connect(path: SharedPaths.socketPath) { return fd }
        if !launched {
            launched = true
            launchApp()
        }
        // The app needs a moment to start and open its socket.
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            usleep(200_000)
            if let fd = try? UnixSocket.connect(path: SharedPaths.socketPath) { return fd }
        }
        return try UnixSocket.connect(path: SharedPaths.socketPath)
    }

    /// The host ships inside VidGrab.app/Contents/MacOS, so Bundle.main is the app bundle.
    private func launchApp() {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else {
            log.error("host is not inside an app bundle; cannot launch VidGrab")
            return
        }
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = ["-g", bundle.path(percentEncoded: false)]
        do {
            try open.run()
        } catch {
            log.error("failed to launch VidGrab: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Best-effort request id for error replies to messages that failed validation.
func requestID(in frame: Data) -> String {
    guard let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
          let id = object["id"] as? String, RequestValidator.isValidID(id)
    else { return "" }
    return id
}

func handle(_ frame: Data, connection: inout AppConnection) -> Data {
    let request: BridgeRequest
    do {
        request = try RequestValidator.decode(frame)
    } catch {
        return BridgeResponse.failure(id: requestID(in: frame), .invalidRequest, "\(error)").encoded()
    }
    do {
        return try connection.send(JSONEncoder().encode(request))
    } catch {
        log.error("relay failed: \(String(describing: error), privacy: .public)")
        return BridgeResponse.failure(id: request.id, .appUnavailable, "VidGrab is not running and could not be started").encoded()
    }
}

// Chrome passes the caller's origin as the first argument.
let origin = CommandLine.arguments.dropFirst().first ?? ""
guard origin.hasPrefix("chrome-extension://") else {
    log.error("refusing to run for origin \(origin, privacy: .public)")
    exit(1)
}

var connection = AppConnection()
while true {
    let frame: Data?
    do {
        frame = try Frame.read(from: STDIN_FILENO)
    } catch {
        log.error("bad frame from browser: \(String(describing: error), privacy: .public)")
        exit(1)
    }
    guard let frame else { exit(0) } // the extension closed the port
    do {
        try Frame.write(handle(frame, connection: &connection), to: STDOUT_FILENO)
    } catch {
        exit(1)
    }
}
