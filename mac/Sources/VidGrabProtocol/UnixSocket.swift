import Foundation

/// Where the app and the host meet. The directory is 0700 and the socket file 0600, and the
/// server also checks the peer's uid, so only processes of the same user can connect.
public enum SharedPaths {
    public static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/VidGrab", directoryHint: .isDirectory)
    }

    public static var socketPath: String {
        supportDirectory.appending(path: "ipc.sock").path(percentEncoded: false)
    }

    public static func ensureSupportDirectory() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDirectory.path(percentEncoded: false))
    }
}

/// Minimal AF_UNIX stream socket helpers over the POSIX API.
public enum UnixSocket {
    public enum SocketError: Error, Equatable {
        case pathTooLong
        case system(String, Int32)
    }

    public static func connect(path: String) throws -> Int32 {
        let fd = try makeSocket()
        var addr = try address(for: path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("connect", code)
        }
        return fd
    }

    public static func listen(path: String, backlog: Int32 = 8) throws -> Int32 {
        let fd = try makeSocket()
        var addr = try address(for: path)
        unlink(path) // stale socket from a previous run
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, backlog) == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("listen", code)
        }
        return fd
    }

    public static func accept(_ listener: Int32) throws -> Int32 {
        while true {
            let fd = Darwin.accept(listener, nil, nil)
            if fd >= 0 {
                disableSigpipe(fd)
                return fd
            }
            if errno == EINTR { continue }
            throw SocketError.system("accept", errno)
        }
    }

    public static func peerUID(_ fd: Int32) -> uid_t? {
        var uid = uid_t()
        var gid = gid_t()
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    private static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        disableSigpipe(fd)
        return fd
    }

    /// A peer hanging up mid-write should surface as EPIPE, not kill the process.
    private static func disableSigpipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func address(for path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw SocketError.pathTooLong }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return addr
    }
}
