import Testing
@testable import VidGrabCore

struct OutputParserTests {
    @Test func parsesFullProgressLine() {
        guard case .progress(let p) = OutputParser.parse("VG|downloading|1048576|4194304|NA|524288.5|6|NA|NA") else {
            Issue.record("expected progress")
            return
        }
        #expect(p.downloadedBytes == 1_048_576)
        #expect(p.totalBytes == 4_194_304)
        #expect(p.bytesPerSecond == 524_288.5)
        #expect(p.etaSeconds == 6)
        #expect(p.fraction == 0.25)
    }

    @Test func fallsBackToEstimateAndFragments() {
        guard case .progress(let p) = OutputParser.parse("VG|downloading|500.0|NA|2000.0|NA|NA|3|12") else {
            Issue.record("expected progress")
            return
        }
        #expect(p.totalBytes == 2000)
        #expect(p.bytesPerSecond == nil)
        #expect(p.fragment == 3)
        #expect(p.fragmentCount == 12)
    }

    @Test func fractionUsesFragmentsWhenSizeUnknown() {
        guard case .progress(let p) = OutputParser.parse("VG|downloading|500|NA|NA|NA|NA|3|12") else {
            Issue.record("expected progress")
            return
        }
        #expect(p.fraction == 0.25)
    }

    @Test func parsesTaggedLines() {
        #expect(OutputParser.parse("VGTITLE|A | B") == .title("A | B"))
        #expect(OutputParser.parse("VGNAME|/d/A [x].mp4") == .workingFile("/d/A [x].mp4"))
        #expect(OutputParser.parse("VGFILE|/d/A [x].mp4") == .file("/d/A [x].mp4"))
        #expect(OutputParser.parse("ERROR: [generic] Unsupported URL") == .error("[generic] Unsupported URL"))
        #expect(OutputParser.parse("VGPP|started|Merger") == .postProcessing("Merger"))
        #expect(OutputParser.parse("VGPP|finished|Merger") == nil)
    }

    @Test(arguments: ["", "[download] 10%", "VG|downloading|1", "WARNING: something"])
    func ignoresOtherLines(_ line: String) {
        #expect(OutputParser.parse(line) == nil)
    }
}
