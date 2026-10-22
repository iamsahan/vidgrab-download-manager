import Foundation
import Testing
@testable import VidGrabProtocol

struct ValidationTests {
    private func decode(_ object: [String: Any]) throws -> BridgeRequest {
        try RequestValidator.decode(JSONSerialization.data(withJSONObject: object))
    }

    private func enqueue(url: String, headers: [String: String]? = nil, format: String? = nil, title: String? = nil) -> [String: Any] {
        var media: [String: Any] = ["url": url]
        if let headers { media["headers"] = headers }
        var object: [String: Any] = ["v": 1, "id": "req-1", "type": "enqueue", "media": media]
        if let format { object["format"] = format }
        if let title { object["title"] = title }
        return object
    }

    @Test func acceptsPingAndDropsExtraFields() throws {
        let request = try decode(["v": 1, "id": "abc", "type": "ping", "title": "ignored", "media": ["url": "https://x.com"]])
        #expect(request == BridgeRequest(id: "abc", type: .ping))
    }

    @Test func acceptsWellFormedEnqueue() throws {
        let request = try decode(enqueue(url: "https://example.com/v.m3u8", format: "137+bestaudio[ext=m4a]/b", title: "My video"))
        #expect(request.media?.url == "https://example.com/v.m3u8")
        #expect(request.format == "137+bestaudio[ext=m4a]/b")
        #expect(request.title == "My video")
    }

    @Test(arguments: [
        "javascript:alert(1)",
        "file:///etc/passwd",
        "ftp://example.com/v.mp4",
        "data:text/html,hi",
        "https://",
        "not a url",
        "https://example.com/" + String(repeating: "a", count: 9_000),
    ])
    func rejectsNonWebURLs(_ url: String) {
        #expect(throws: ValidationError.invalidField("media.url")) { try decode(enqueue(url: url)) }
    }

    @Test func keepsOnlyAllowedHeadersWithoutControlCharacters() throws {
        let request = try decode(enqueue(url: "https://example.com/v.mp4", headers: [
            "Cookie": "session=abc#1",
            "Referer": "https://example.com/watch",
            "Authorization": "Bearer secret",
            "User-Agent": "Mozilla\r\nX-Injected: 1",
        ]))
        #expect(request.media?.headers == ["cookie": "session=abc#1", "referer": "https://example.com/watch"])
    }

    @Test(arguments: ["b; rm -rf ~", "best video", "$(whoami)", "`id`", "", String(repeating: "b", count: 201)])
    func rejectsUnsafeFormatSelectors(_ format: String) {
        #expect(throws: ValidationError.invalidField("format")) {
            try decode(enqueue(url: "https://example.com/v.mp4", format: format))
        }
    }

    @Test func stripsControlCharactersAndCapsTitle() throws {
        let request = try decode(enqueue(url: "https://example.com/v.mp4", title: "  Hello\u{0}\u{1B}[31m world\n" + String(repeating: "x", count: 400)))
        #expect(request.title?.hasPrefix("Hello[31m world") == true)
        #expect(request.title?.count == RequestValidator.maxTitleLength)
    }

    @Test func rejectsWrongVersionBadIDAndOversizedMessages() throws {
        #expect(throws: ValidationError.unsupportedVersion(2)) { try decode(["v": 2, "id": "a", "type": "ping"]) }
        #expect(throws: ValidationError.invalidField("id")) { try decode(["v": 1, "id": "../etc", "type": "ping"]) }
        #expect(throws: ValidationError.malformed) { try decode(["v": 1, "id": "a", "type": "shell"]) }
        let huge = Data(count: BridgeProtocol.maxMessageBytes + 1)
        #expect(throws: ValidationError.tooLarge) { try RequestValidator.decode(huge) }
    }

    @Test func probeAndEnqueueRequireMedia() {
        #expect(throws: ValidationError.invalidField("media")) { try decode(["v": 1, "id": "a", "type": "probe"]) }
    }

    @Test func jobsRequestNeedsOneToTwentyUUIDs() throws {
        let id = UUID().uuidString
        let request = try decode(["v": 1, "id": "j1", "type": "jobs", "jobIds": [id], "media": ["url": "https://x.com"]])
        #expect(request == BridgeRequest(id: "j1", type: .jobs, jobIds: [id]))

        for bad: Any in [[String](), ["not-a-uuid"], Array(repeating: id, count: 21)] {
            #expect(throws: ValidationError.invalidField("jobIds")) {
                try decode(["v": 1, "id": "j1", "type": "jobs", "jobIds": bad])
            }
        }
        #expect(throws: ValidationError.invalidField("jobIds")) { try decode(["v": 1, "id": "j1", "type": "jobs"]) }
    }

    @Test func otherRequestTypesDropJobIds() throws {
        let request = try decode(["v": 1, "id": "p", "type": "ping", "jobIds": [UUID().uuidString]])
        #expect(request.jobIds == nil)
    }
}
