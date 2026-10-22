import Foundation
import Testing
@testable import VidGrabCore

struct YtDlpArgumentsTests {
    private let url = URL(string: "https://example.com/watch?v=1")!
    private let directory = URL(filePath: "/tmp/Downloads", directoryHint: .isDirectory)

    @Test func downloadIgnoresUserConfigAndEndsWithURLAfterSeparator() {
        let args = YtDlpArguments.download(url: url, format: nil, directory: directory, ffmpeg: nil, headerConfig: nil)
        #expect(args.first == "--ignore-config")
        #expect(Array(args.suffix(2)) == ["--", url.absoluteString])
        #expect(!args.contains("--config-locations"))
        #expect(args.contains(YtDlpArguments.defaultFormat))
    }

    @Test func urlThatLooksLikeAnOptionStaysAPositionalArgument() {
        let hostile = URL(string: "https://example.com/--exec=touch%20pwned")!
        let args = YtDlpArguments.download(url: hostile, format: nil, directory: directory, ffmpeg: nil, headerConfig: nil)
        let separator = args.lastIndex(of: "--")
        #expect(separator == args.count - 2)
        #expect(!args.contains("--exec"))
    }

    @Test func passesHeaderConfigFormatAndFfmpeg() {
        let config = URL(filePath: "/tmp/h.conf")
        let ffmpeg = URL(filePath: "/opt/homebrew/bin/ffmpeg")
        let args = YtDlpArguments.download(url: url, format: "22", directory: directory, ffmpeg: ffmpeg, headerConfig: config)
        #expect(args.containsPair("--config-locations", "/tmp/h.conf"))
        #expect(args.containsPair("--format", "22"))
        #expect(args.containsPair("--ffmpeg-location", "/opt/homebrew/bin/ffmpeg"))
        #expect(args.containsPair("--paths", "/tmp/Downloads/"))
    }

    @Test func appliesFilenameTemplateAndSpeedLimit() {
        let args = YtDlpArguments.download(
            url: url, format: nil, directory: directory, ffmpeg: nil, headerConfig: nil,
            outputTemplate: FilenameStyle.siteFolder.template, rateLimit: 2_000_000
        )
        #expect(args.containsPair("--output", "%(extractor_key)s/%(title).180B [%(id)s].%(ext)s"))
        #expect(args.containsPair("--limit-rate", "2000000"))
        #expect(Array(args.suffix(2)) == ["--", url.absoluteString])

        let unlimited = YtDlpArguments.download(url: url, format: nil, directory: directory, ffmpeg: nil, headerConfig: nil)
        #expect(!unlimited.contains("--limit-rate"))
        #expect(unlimited.containsPair("--output", YtDlpArguments.defaultOutputTemplate))
    }

    @Test func probeSkipsDownload() {
        let args = YtDlpArguments.probe(url: url, headerConfig: nil)
        #expect(args.contains("--dump-single-json"))
        #expect(args.contains("--skip-download"))
        #expect(Array(args.suffix(2)) == ["--", url.absoluteString])
    }
}

extension Array where Element == String {
    func containsPair(_ option: String, _ value: String) -> Bool {
        indices.dropLast().contains { self[$0] == option && self[$0 + 1] == value }
    }
}
