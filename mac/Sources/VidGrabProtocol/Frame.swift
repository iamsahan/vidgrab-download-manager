import Foundation

/// Length-prefixed frames: a 32-bit little-endian byte count followed by UTF-8 JSON.
/// This is Chrome's native messaging format, reused for the host-to-app socket.
public enum Frame {
    public enum FrameError: Error, Equatable {
        case tooLarge(Int)
        case truncated
        case io(Int32)
    }

    public static func encode(_ payload: Data) -> Data {
        var length = UInt32(payload.count).littleEndian
        var out = Data(bytes: &length, count: 4)
        out.append(payload)
        return out
    }

    /// Reads one frame from a blocking descriptor. Returns nil on a clean EOF between frames.
    public static func read(from fd: Int32, maxBytes: Int = BridgeProtocol.maxMessageBytes) throws -> Data? {
        guard let header = try readExactly(fd, count: 4, allowEOF: true) else { return nil }
        let length = Int(header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
        guard length <= maxBytes else { throw FrameError.tooLarge(length) }
        guard length > 0 else { return Data() }
        guard let payload = try readExactly(fd, count: length, allowEOF: false) else { throw FrameError.truncated }
        return payload
    }

    public static func write(_ payload: Data, to fd: Int32) throws {
        guard payload.count <= BridgeProtocol.maxMessageBytes else { throw FrameError.tooLarge(payload.count) }
        let frame = encode(payload)
        try frame.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw FrameError.io(errno)
                }
                offset += written
            }
        }
    }

    private static func readExactly(_ fd: Int32, count: Int, allowEOF: Bool) throws -> Data? {
        var buffer = Data(count: count)
        var offset = 0
        while offset < count {
            let received = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress! + offset, count - offset)
            }
            if received == 0 {
                if offset == 0 && allowEOF { return nil }
                throw FrameError.truncated
            }
            if received < 0 {
                if errno == EINTR { continue }
                throw FrameError.io(errno)
            }
            offset += received
        }
        return buffer
    }
}
