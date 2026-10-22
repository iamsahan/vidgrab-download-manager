import Foundation
import Testing
@testable import VidGrabProtocol

struct FrameTests {
    /// A connected socket pair; both ends are closed when the test finishes.
    private final class Pair {
        let a: Int32
        let b: Int32

        init() throws {
            var fds: [Int32] = [0, 0]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw POSIXError(.EIO) }
            a = fds[0]
            b = fds[1]
        }

        deinit {
            close(a)
            close(b)
        }
    }

    @Test func roundTripsFramesInOrder() throws {
        let pair = try Pair()
        try Frame.write(Data(#"{"a":1}"#.utf8), to: pair.a)
        try Frame.write(Data(), to: pair.a)
        #expect(try Frame.read(from: pair.b) == Data(#"{"a":1}"#.utf8))
        #expect(try Frame.read(from: pair.b) == Data())
    }

    @Test func encodesLittleEndianLength() {
        #expect(Array(Frame.encode(Data([0xAA, 0xBB]))) == [2, 0, 0, 0, 0xAA, 0xBB])
    }

    @Test func returnsNilOnCleanEOF() throws {
        let pair = try Pair()
        shutdown(pair.a, SHUT_WR)
        #expect(try Frame.read(from: pair.b) == nil)
    }

    @Test func rejectsOversizedLengthBeforeReadingPayload() throws {
        let pair = try Pair()
        var length = UInt32(BridgeProtocol.maxMessageBytes + 1).littleEndian
        _ = write(pair.a, &length, 4)
        #expect(throws: Frame.FrameError.tooLarge(BridgeProtocol.maxMessageBytes + 1)) { try Frame.read(from: pair.b) }
    }

    @Test func reportsTruncatedPayload() throws {
        let pair = try Pair()
        var length = UInt32(10).littleEndian
        _ = write(pair.a, &length, 4)
        _ = write(pair.a, "abc", 3)
        shutdown(pair.a, SHUT_WR)
        #expect(throws: Frame.FrameError.truncated) { try Frame.read(from: pair.b) }
    }
}
