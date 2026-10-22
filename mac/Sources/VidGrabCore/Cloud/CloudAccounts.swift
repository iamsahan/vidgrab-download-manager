import Foundation
import Observation
import os

/// A connected cloud account. Tokens live only here and in the secret store.
struct CloudAccount: Codable, Sendable, Equatable {
    var provider: CloudProvider
    var email: String
    var refreshToken: String
    var accessToken: String?
    var expiresAt: Date?
    /// Scopes granted at the last sign-in or refresh; nil for accounts saved before tracking.
    var scopes: [String]?
}

/// The connected Google Drive account: completes sign-in, keeps access tokens fresh,
/// and disconnects. Credentials are persisted in the Keychain, one item per provider.
@MainActor
@Observable
public final class CloudAccounts {
    /// Email per connected provider; the only account data views observe.
    public private(set) var emails: [CloudProvider: String] = [:]
    /// Granted scopes per connected provider.
    public private(set) var grantedScopes: [CloudProvider: Set<String>] = [:]

    @ObservationIgnored private var records: [CloudProvider: CloudAccount] = [:]
    @ObservationIgnored private var refreshes: [CloudProvider: Task<String, Error>] = [:]
    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let log = Logger(subsystem: "dev.vidgrab.app", category: "cloud")

    public init(secrets: SecretStore = KeychainSecretStore(), session: URLSession = .shared) {
        self.secrets = secrets
        self.session = session
        for provider in CloudProvider.allCases {
            guard let data = secrets.read(provider.rawValue),
                  let account = try? JSONDecoder().decode(CloudAccount.self, from: data)
            else { continue }
            records[provider] = account
            emails[provider] = account.email
            grantedScopes[provider] = Set(account.scopes ?? [])
        }
    }

    public func hasScope(_ provider: CloudProvider, _ scope: String) -> Bool {
        grantedScopes[provider]?.contains { OAuthConfiguration.contains($0, scope) } ?? false
    }

    public var connectedProviders: [CloudProvider] {
        CloudProvider.allCases.filter { emails[$0] != nil }
    }

    public func email(for provider: CloudProvider) -> String? {
        emails[provider]
    }

    /// Exchanges the code from the browser callback for tokens and stores the account.
    public func completeSignIn(_ request: AuthorizationRequest, callback: URL) async throws {
        let configuration = request.configuration
        let code = try configuration.authorizationCode(from: callback, expecting: request.state)
        let tokens = try await OAuthClient(session: session).exchange(configuration, code: code, verifier: request.pkce.verifier)
        guard let refreshToken = tokens.refreshToken else { throw OAuthError.malformedResponse }
        guard configuration.grantsUpload(tokens.scope) else {
            // Don't keep a connection that can't upload; revoke what was granted.
            if configuration.provider == .googleDrive { await revokeGoogle(refreshToken) }
            throw OAuthError.uploadPermissionDenied(configuration.provider)
        }
        let email = try await fetchEmail(configuration.provider, accessToken: tokens.accessToken)
        try save(CloudAccount(
            provider: configuration.provider,
            email: email,
            refreshToken: refreshToken,
            accessToken: tokens.accessToken,
            expiresAt: tokens.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) },
            scopes: tokens.scope.map { $0.split(separator: " ").map(String.init) } ?? configuration.scopes
        ))
        // Uploads still work if only the library permission was declined, so keep the account.
        if configuration.requestsLibrary, let granted = tokens.scope,
           !OAuthConfiguration.contains(granted, OAuthConfiguration.driveReadScope) {
            throw OAuthError.libraryPermissionDenied
        }
    }

    /// Forgets the account and revokes its Google tokens.
    public func disconnect(_ provider: CloudProvider) async {
        let record = records[provider]
        forget(provider)
        if provider == .googleDrive, let token = record?.refreshToken {
            await revokeGoogle(token)
        }
    }

    private func revokeGoogle(_ token: String) async {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        _ = try? await HTTP(session: session).send(request, body: FormBody.encode(["token": token]))
    }

    /// A valid access token, refreshing it when it is about to expire. Concurrent callers
    /// share one refresh.
    public func accessToken(for provider: CloudProvider, clientID: String, forceRefresh: Bool = false) async throws -> String {
        guard let record = records[provider] else { throw CloudError.notConnected(provider) }
        if !forceRefresh, let token = record.accessToken, let expiry = record.expiresAt, expiry > Date().addingTimeInterval(60) {
            return token
        }
        if let pending = refreshes[provider] { return try await pending.value }

        let task = Task { try await refresh(provider, clientID: clientID) }
        refreshes[provider] = task
        defer { refreshes[provider] = nil }
        return try await task.value
    }

    private func refresh(_ provider: CloudProvider, clientID: String) async throws -> String {
        guard var record = records[provider] else { throw CloudError.notConnected(provider) }
        let configuration = try OAuthConfiguration.forProvider(provider, clientID: clientID)
        let tokens: TokenResponse
        do {
            tokens = try await OAuthClient(session: session).refresh(configuration, refreshToken: record.refreshToken)
        } catch OAuthError.invalidGrant {
            log.error("\(provider.rawValue, privacy: .public) refresh token rejected; disconnecting")
            forget(provider)
            throw CloudError.reconnectNeeded(provider)
        }
        record.accessToken = tokens.accessToken
        record.expiresAt = tokens.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) }
        // Keep a rotated refresh token if the server sends one.
        if let rotated = tokens.refreshToken { record.refreshToken = rotated }
        if let scope = tokens.scope { record.scopes = scope.split(separator: " ").map(String.init) }
        try save(record)
        return tokens.accessToken
    }

    private func fetchEmail(_ provider: CloudProvider, accessToken: String) async throws -> String {
        let url = switch provider {
        case .googleDrive: URL(string: "https://www.googleapis.com/oauth2/v3/userinfo")!
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await HTTP(session: session).send(request)
        guard response.statusCode == 200 else { throw CloudError.http(response.statusCode, HTTP.errorMessage(data)) }
        let object = try HTTP.json(data)
        let email = object["email"] as? String
        return email ?? provider.displayName
    }

    private func save(_ account: CloudAccount) throws {
        try secrets.write(JSONEncoder().encode(account), for: account.provider.rawValue)
        records[account.provider] = account
        emails[account.provider] = account.email
        grantedScopes[account.provider] = Set(account.scopes ?? [])
    }

    private func forget(_ provider: CloudProvider) {
        secrets.delete(provider.rawValue)
        records[provider] = nil
        emails[provider] = nil
        grantedScopes[provider] = nil
    }
}
