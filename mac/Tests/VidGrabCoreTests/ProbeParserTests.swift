import Foundation
import Testing
import VidGrabProtocol
@testable import VidGrabCore

struct ProbeParserTests {
    private func parse(_ info: [String: Any]) throws -> ProbeResult {
        try ProbeParser.parse(JSONSerialization.data(withJSONObject: info))
    }

    private func format(_ id: String, ext: String = "mp4", height: Int? = nil, vcodec: String, acodec: String, tbr: Double = 0, size: Int? = nil, drm: Bool = false) -> [String: Any] {
        var f: [String: Any] = ["format_id": id, "ext": ext, "vcodec": vcodec, "acodec": acodec, "tbr": tbr, "has_drm": drm]
        if let height { f["height"] = height }
        if let size { f["filesize"] = size }
        return f
    }

    @Test func groupsAdaptiveFormatsByHeightPreferringH264() throws {
        let result = try parse([
            "title": "Demo",
            "duration": 120,
            "formats": [
                format("sb0", ext: "mhtml", vcodec: "none", acodec: "none"),
                format("140", ext: "m4a", vcodec: "none", acodec: "mp4a.40.2", tbr: 128, size: 2_000),
                format("251", ext: "webm", vcodec: "none", acodec: "opus", tbr: 160, size: 2_500),
                format("137", height: 1080, vcodec: "avc1.640028", acodec: "none", tbr: 4_000, size: 50_000),
                format("248", ext: "webm", height: 1080, vcodec: "vp9", acodec: "none", tbr: 6_000, size: 60_000),
                format("18", height: 360, vcodec: "avc1.42001E", acodec: "mp4a.40.2", tbr: 600, size: 9_000),
            ],
        ])
        #expect(result.title == "Demo")
        #expect(result.durationSeconds == 120)
        #expect(result.options.map(\.height) == [1080, 360, nil])

        let hd = result.options[0]
        #expect(hd.selector == "137+bestaudio[ext=m4a]/137+bestaudio")
        #expect(hd.approxBytes == 52_000) // video + the m4a track
        #expect(result.options[1].selector == "18")
        #expect(result.options[2].audioOnly)
        #expect(result.options[2].ext == "m4a")
    }

    @Test func throwsWhenEveryFormatIsDRMProtected() {
        #expect(throws: ProbeError.drmProtected) {
            try parse(["title": "Movie", "formats": [format("hls-1", height: 720, vcodec: "avc1", acodec: "mp4a", drm: true)]])
        }
    }

    @Test func directFileWithoutFormatsGetsSingleBestOption() throws {
        let result = try parse(["title": "clip", "ext": "mp4", "filesize": 1_234])
        #expect(result.options.count == 1)
        #expect(result.options[0].selector == YtDlpArguments.defaultFormat)
        #expect(result.options[0].approxBytes == 1_234)
    }

    @Test func usesFirstPlaylistEntryAndDropsUnsafeFormatIDs() throws {
        let result = try parse([
            "_type": "playlist",
            "entries": [[
                "title": "Entry",
                "thumbnail": "javascript:alert(1)",
                "formats": [
                    format("bad id;rm", height: 720, vcodec: "avc1", acodec: "mp4a"),
                    format("hls-720", height: 720, vcodec: "avc1", acodec: "mp4a"),
                ],
            ]],
        ])
        #expect(result.title == "Entry")
        #expect(result.thumbnail == nil)
        #expect(result.options.map(\.selector) == ["hls-720"])
    }

    @Test func rejectsNonJSON() {
        #expect(throws: ProbeError.unreadable) { try ProbeParser.parse(Data("nope".utf8)) }
    }
}
