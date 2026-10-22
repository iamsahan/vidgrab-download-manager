import AppKit
import AuthenticationServices
import VidGrabCore

/// Runs the provider's sign-in page in Apple's authentication browser sheet. The app never
/// sees the password; it only receives the one-time code on the redirect URL.
@MainActor
final class CloudSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum Failure: Error {
        case cancelled
    }

    private var session: ASWebAuthenticationSession?

    func connect(_ provider: CloudProvider, clientID: String, accounts: CloudAccounts, includeLibrary: Bool = false) async throws {
        let configuration = try OAuthConfiguration.forProvider(provider, clientID: clientID, includeLibrary: includeLibrary)
        let request = configuration.authorizationRequest()
        let callback = try await authenticate(url: request.url, callbackScheme: configuration.callbackScheme)
        try await accounts.completeSignIn(request, callback: callback)
    }

    private func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = Self.makeSession(url: url, callbackScheme: callbackScheme) { result in
                continuation.resume(with: result)
            }
            session.presentationContextProvider = self
            // Don't reuse browser cookies: every connect asks which account to use.
            session.prefersEphemeralWebBrowserSession = true
            self.session = session
            if !session.start() {
                continuation.resume(throwing: Failure.cancelled)
            }
        }
    }

    /// Built outside the main actor on purpose: AuthenticationServices calls the completion
    /// handler on its own XPC queue, and a main-actor closure would trap there under Swift 6's
    /// runtime isolation checks. Resuming a continuation is safe from any thread.
    private nonisolated static func makeSession(
        url: URL,
        callbackScheme: String,
        completion: @escaping @Sendable (Result<URL, Error>) -> Void
    ) -> ASWebAuthenticationSession {
        ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callback, error in
            if let callback {
                completion(.success(callback))
            } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                completion(.failure(Failure.cancelled))
            } else {
                completion(.failure(error ?? Failure.cancelled))
            }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let anchor: @MainActor () -> ASPresentationAnchor = {
            NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } ?? ASPresentationAnchor()
        }
        // AppKit calls this on the main thread today; hop there if that ever changes.
        if Thread.isMainThread {
            return MainActor.assumeIsolated(anchor)
        }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(anchor) }
    }
}
