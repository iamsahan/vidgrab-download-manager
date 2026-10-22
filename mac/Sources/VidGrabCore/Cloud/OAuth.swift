import CryptoKit
import Foundation

/// OAuth 2.0 authorization-code flow with PKCE for public (native) clients. There is no
/// client secret: the PKCE verifier proves the token request comes from the app that started
/// the sign-in, and `state` ties the browser callback to that sign-in.
public struct OAuthConfiguration: Sendable, Equatable {
    public var provider: CloudProvider
    public var clientID: String
    public var authorizeURL: URL
    public var tokenURL: URL
    public var redirectURI: String
    public var scopes: [String]
    public var extraParameters: [String: String]

    public var callbackScheme: String {
        URL(string: redirectURI)?.scheme ?? ""
    }

    /// The scope uploads depend on. Google lets people untick it on the consent screen, so
    /// sign-in checks it was actually granted.
    public var uploadScope: String {
        switch provider {
        case .googleDrive: "https://www.googleapis.com/auth/drive.file"
        }
    }

    /// True when the token response lists the upload scope. A response without a scope list is
    /// trusted.
    func grantsUpload(_ grantedScopes: String?) -> Bool {
        guard let grantedScopes else { return true }
        return Self.contains(grantedScopes, uploadScope)
    }

    /// Exact or resource-qualified match in a space-separated scope list.
    static func contains(_ grantedScopes: String, _ scope: String) -> Bool {
        let wanted = scope.lowercased()
        return grantedScopes.lowercased().split(separator: " ").contains { $0 == wanted || $0.hasSuffix("/" + wanted) }
    }

    /// Read-only Drive access for the Drive Library. Restricted scope, requested only on opt-in.
    public static let driveReadScope = "https://www.googleapis.com/auth/drive.readonly"

    public static func forProvider(_ provider: CloudProvider, clientID: String, includeLibrary: Bool = false) throws -> OAuthConfiguration {
        switch provider {
        case .googleDrive: try google(clientID: clientID, includeLibrary: includeLibrary)
        }
    }

    /// True when this sign-in also asks for Drive Library access.
    public var requestsLibrary: Bool {
        scopes.contains(Self.driveReadScope)
    }

    /// Google "iOS" OAuth client (also used by macOS apps). Its redirect is the reversed client
    /// ID scheme, which Google accepts without a secret.
    public static func google(clientID: String, includeLibrary: Bool = false) throws -> OAuthConfiguration {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ".apps.googleusercontent.com"
        let prefix = id.hasSuffix(suffix) ? String(id.dropLast(suffix.count)) : ""
        guard !prefix.isEmpty, prefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw OAuthError.invalidClientID(.googleDrive)
        }
        var scopes = ["openid", "email", "https://www.googleapis.com/auth/drive.file"]
        var parameters = ["prompt": "consent select_account"]
        if includeLibrary {
            // Incremental authorization: keep what was granted before and add read access.
            scopes.append(driveReadScope)
            parameters["include_granted_scopes"] = "true"
        }
        return OAuthConfiguration(
            provider: .googleDrive,
            clientID: id,
            authorizeURL: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenURL: URL(string: "https://oauth2.googleapis.com/token")!,
            redirectURI: "com.googleusercontent.apps.\(prefix):/oauth2redirect",
            scopes: scopes,
            extraParameters: parameters
        )
    }

    public func authorizationRequest(pkce: PKCE = .generate(), state: String = OAuthRandom.token()) -> AuthorizationRequest {
        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        items += extraParameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        components.queryItems = items
        return AuthorizationRequest(configuration: self, pkce: pkce, state: state, url: components.url!)
    }

    /// Extracts the authorization code from the browser callback, rejecting mismatched state.
    public func authorizationCode(from callback: URL, expecting state: String) throws -> String {
        guard callback.absoluteString.hasPrefix(redirectURI) else { throw OAuthError.malformedResponse }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            throw OAuthError.denied(value("error_description") ?? error)
        }
        guard value("state") == state else { throw OAuthError.stateMismatch }
        guard let code = value("code"), !code.isEmpty else { throw OAuthError.malformedResponse }
        return code
    }

    func codeExchangeBody(code: String, verifier: String) -> Data {
        FormBody.encode([
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI,
        ])
    }

    func refreshBody(refreshToken: String) -> Data {
        FormBody.encode([
            "client_id": clientID,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
        ])
    }
}

public struct AuthorizationRequest: Sendable {
    public let configuration: OAuthConfiguration
    public let pkce: PKCE
    public let state: String
    public let url: URL
}

public struct PKCE: Sendable, Equatable {
    public let verifier: String

    public init(verifier: String) {
        self.verifier = verifier
    }

    public static func generate() -> PKCE {
        PKCE(verifier: OAuthRandom.token(bytes: 48))
    }

    /// S256: base64url(SHA-256(verifier)).
    public var challenge: String {
        Base64URL.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
    }
}

public enum OAuthError: Error, Equatable, LocalizedError {
    case invalidClientID(CloudProvider)
    case stateMismatch
    case denied(String)
    case malformedResponse
    case invalidGrant
    case tokenRequestFailed(String)
    case uploadPermissionDenied(CloudProvider)
    case libraryPermissionDenied

    public var errorDescription: String? {
        switch self {
        case .invalidClientID:
            "Enter a Google OAuth client ID ending in .apps.googleusercontent.com."
        case .stateMismatch:
            "The sign-in response didn't match this request. Try again."
        case .denied(let reason):
            "Sign-in was declined: \(reason)"
        case .malformedResponse:
            "The sign-in service sent an unexpected reply."
        case .invalidGrant:
            "Access was revoked or expired. Connect the account again."
        case .tokenRequestFailed(let message):
            "Sign-in failed: \(message)"
        case .uploadPermissionDenied:
            "Google Drive access wasn't granted. Connect again and tick “See, edit, create, and delete only the specific Google Drive files you use with this app”."
        case .libraryPermissionDenied:
            "Drive read access wasn't granted, so the Drive Library can't show your videos. Try again and allow “See and download all your Google Drive files”."
        }
    }
}

struct TokenResponse: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?
    /// Space-separated scopes actually granted.
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case scope
    }
}

/// Token endpoint calls for one provider configuration.
struct OAuthClient: Sendable {
    let session: URLSession

    func exchange(_ configuration: OAuthConfiguration, code: String, verifier: String) async throws -> TokenResponse {
        try await post(configuration.tokenURL, body: configuration.codeExchangeBody(code: code, verifier: verifier))
    }

    func refresh(_ configuration: OAuthConfiguration, refreshToken: String) async throws -> TokenResponse {
        try await post(configuration.tokenURL, body: configuration.refreshBody(refreshToken: refreshToken))
    }

    private func post(_ url: URL, body: Data) async throws -> TokenResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await HTTP(session: session).send(request, body: body)
        guard (200..<300).contains(response.statusCode) else {
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            if object?["error"] as? String == "invalid_grant" { throw OAuthError.invalidGrant }
            let message = (object?["error_description"] ?? object?["error"]) as? String
            throw OAuthError.tokenRequestFailed(message ?? "HTTP \(response.statusCode)")
        }
        guard let token = try? JSONDecoder().decode(TokenResponse.self, from: data), !token.accessToken.isEmpty else {
            throw OAuthError.malformedResponse
        }
        return token
    }
}

public enum OAuthRandom {
    /// URL-safe random string from the system CSPRNG.
    public static func token(bytes: Int = 32) -> String {
        var generator = SystemRandomNumberGenerator()
        return Base64URL.encode(Data((0..<bytes).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum FormBody {
    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    static func encode(_ fields: [String: String]) -> Data {
        let pairs = fields.sorted { $0.key < $1.key }.map { key, value in
            "\(escape(key))=\(escape(value))"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }

    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}
