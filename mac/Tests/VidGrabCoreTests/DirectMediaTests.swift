import Foundation
import Testing
@testable import VidGrabCore

struct DirectMediaTests {
    private let hls = URL(string: "https://c8809d18aa.mjedge.net/v/123/master.m3u8?token=a.b")!

    @Test func fileStemDropsPathAndExtension() {
        #expect(DirectMedia.fileStem(of: hls) == "master")
        #expect(DirectMedia.fileStem(of: URL(string: "https://videos01.example/remote_control.php?file=x")!) == "remote_control")
    }

    @Test func placeholderTitles() {
        #expect(DirectMedia.isPlaceholderTitle("master", for: hls))
        #expect(DirectMedia.isPlaceholderTitle(" Master ", for: hls))
        #expect(DirectMedia.isPlaceholderTitle("master.m3u8", for: hls))
        #expect(DirectMedia.isPlaceholderTitle("c8809d18aa.mjedge.net", for: hls))
        #expect(DirectMedia.isPlaceholderTitle("", for: hls))
        #expect(!DirectMedia.isPlaceholderTitle("Great video", for: hls))
    }

    @Test func urlHashIsStableAndDistinct() {
        let other = URL(string: "https://c8809d18aa.mjedge.net/v/456/master.m3u8")!
        #expect(DirectMedia.urlHash(hls) == DirectMedia.urlHash(hls))
        #expect(DirectMedia.urlHash(hls) != DirectMedia.urlHash(other))
        #expect(DirectMedia.urlHash(hls).count == 10)
    }

    @Test func downloadRenamesPlaceholderTitleAndID() {
        let args = YtDlpArguments.download(
            url: hls, format: nil, directory: URL(filePath: "/tmp"), ffmpeg: nil, headerConfig: nil, title: #"A\B: 50% off"#
        )
        #expect(args.containsTriple("--replace-in-metadata", "title", "(?is)^master$", #"A\\B: 50% off"#))
        #expect(args.containsTriple("--replace-in-metadata", "id", "(?is)^master([.?].*)?$", DirectMedia.urlHash(hls)))
        #expect(Array(args.suffix(2)) == ["--", hls.absoluteString])
    }

    @Test func placeholderOrMissingTitleOnlyRenamesID() {
        for title in [nil, "master"] as [String?] {
            let args = YtDlpArguments.placeholderNaming(url: hls, title: title)
            #expect(args == ["--replace-in-metadata", "id", "(?is)^master([.?].*)?$", DirectMedia.urlHash(hls)])
        }
    }

    @Test func regexEscapesEverythingButWordCharacters() {
        #expect(YtDlpArguments.pythonRegexEscape("a.b(c)_1é") == #"a\.b\(c\)_1\é"#)
    }

    @MainActor @Test func enqueueIgnoresPlaceholderTitle() throws {
        let dir = try TempDirectory()
        let manager = DownloadManager(stateFile: dir.url.appending(path: "state.json"), settings: AppSettings(downloadDirectory: dir.url), toolchain: nil)
        let real = manager.enqueue(url: hls, title: "Great video")
        #expect(manager.item(real)?.title == "Great video")
        #expect(manager.item(real)?.requestedTitle == "Great video")

        let other = URL(string: "https://cdn.example/x/master.m3u8")!
        let placeholder = manager.enqueue(url: other, title: "master")
        #expect(manager.item(placeholder)?.title == "cdn.example")
        #expect(manager.item(placeholder)?.requestedTitle == nil)
    }
}

private extension Array where Element == String {
    func containsTriple(_ a: String, _ b: String, _ c: String, _ d: String) -> Bool {
        indices.contains { $0 + 3 < count && self[$0] == a && self[$0 + 1] == b && self[$0 + 2] == c && self[$0 + 3] == d }
    }
}
