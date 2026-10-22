import Foundation

/// Thin URLSession wrapper: returns the status instead of throwing, and never follows
/// redirects (Google Drive answers upload chunks with 308, which must not be followed).
struct HTTP: Sendable {
    let session: URLSession

    func send(_ request: URLRequest, body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            if let body {
                (data, response) = try await session.upload(for: request, from: body, delegate: NoRedirects.shared)
            } else {
                (data, response) = try await session.data(for: request, delegate: NoRedirects.shared)
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        guard let http = response as? HTTPURLResponse else { throw CloudError.invalidResponse }
        return (data, http)
    }

    /// Sends with a bearer token, refreshing and retrying once on 401.
    func authorized(_ request: URLRequest, body: Data? = nil, token: CloudUploader.TokenProvider) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.setValue("Bearer \(try await token(false))", forHTTPHeaderField: "Authorization")
        let first = try await send(request, body: body)
        guard first.1.statusCode == 401 else { return first }
        request.setValue("Bearer \(try await token(true))", forHTTPHeaderField: "Authorization")
        return try await send(request, body: body)
    }

    /// The "message" from Google error bodies: {"error": {"message": "..."}}.
    static func errorMessage(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
        return (object["error_description"] ?? object["error"]) as? String ?? ""
    }

    static func json(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudError.invalidResponse
        }
        return object
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
