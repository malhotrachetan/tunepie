import AppKit
import AuthenticationServices
import CryptoKit
import Foundation

enum SpotifyError: LocalizedError {
    case message(String)
    case notConnected
    /// Development-mode Spotify apps only accept allowlisted accounts.
    case notRegistered
    /// The sign-in predates a permission Tunepie now asks for.
    case missingPermission
    /// Spotify sent a long Retry-After; every call is held until then.
    case rateLimited(until: Date)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .notConnected: return "Tunepie isn't connected to Spotify yet."
        case .notRegistered: return "This Spotify account isn't on Tunepie's early-access list yet."
        case .missingPermission: return "Sign in again to let Tunepie use your Liked Songs."
        case .rateLimited(let until):
            let time = until.formatted(date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated,
                                       time: .shortened)
            return "Spotify has paused Tunepie for too many requests. Try again after \(time)."
        }
    }
}

/// Authorization Code with PKCE. No client secret is shipped or needed.
///
/// The redirect is a custom scheme (`tunepie-auth://callback`) caught by
/// ASWebAuthenticationSession, so sign-in happens in a system sheet. A
/// `http://127.0.0.1:<port>/…` redirect is also supported via a loopback listener.
@MainActor
final class SpotifyAuth: NSObject {
    static let scopes = [
        "user-read-currently-playing",
        "user-read-playback-state",
        "playlist-read-private",
        "playlist-read-collaborative",
        "playlist-modify-private",
        "playlist-modify-public",
        "user-library-read",
        "user-library-modify",
    ]

    private let store: TokenStore
    private var accessToken: String?
    private var expiry = Date.distantPast
    private var refreshTask: Task<String, Error>?
    private var webSession: ASWebAuthenticationSession?
    private let loopback = LoopbackServer()
    weak var presentationWindow: NSWindow?

    init(store: TokenStore) {
        self.store = store
    }

    var isConnected: Bool { store.credentials != nil }
    var connectedClientID: String? { store.credentials?.clientID }

    /// True when the current sign-in includes every scope Tunepie asks for.
    var hasAllScopes: Bool {
        guard let granted = store.credentials?.scope else { return false }
        let set = Set(granted.split(separator: " ").map(String.init))
        return Self.scopes.allSatisfy(set.contains)
    }

    func login(clientID rawClientID: String, redirectURI: String) async throws {
        let clientID = rawClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else { throw SpotifyError.message("No Spotify Client ID is set.") }
        let verifier = Self.randomURLSafe(byteCount: 64)
        let state = Self.randomURLSafe(byteCount: 16)
        var comps = URLComponents(string: "https://accounts.spotify.com/authorize")!
        comps.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: Self.challenge(for: verifier)),
            .init(name: "state", value: state),
            .init(name: "scope", value: Self.scopes.joined(separator: " ")),
        ]
        let url = comps.url!

        let query: [String: String]
        if let redirect = URL(string: redirectURI), redirect.scheme == "http",
           redirect.host == "127.0.0.1", let port = redirect.port {
            query = try await loopback.waitForCallback(port: UInt16(port)) { NSWorkspace.shared.open(url) }
        } else {
            let scheme = URL(string: redirectURI)?.scheme ?? "tunepie-auth"
            let callback = try await webAuth(url: url, scheme: scheme)
            var q: [String: String] = [:]
            URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?
                .forEach { q[$0.name] = $0.value ?? "" }
            query = q
        }

        if let error = query["error"] {
            if error == "access_denied" { throw CancellationError() }
            throw SpotifyError.message("Spotify sign-in failed: \(error).")
        }
        guard query["state"] == state, let code = query["code"] else {
            throw SpotifyError.message("Spotify sent back an unexpected sign-in response. Try again.")
        }
        let token = try await tokenRequest([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "client_id": clientID,
            "code_verifier": verifier,
        ])
        apply(token, clientID: clientID)
    }

    func cancelLogin() {
        webSession?.cancel()
        webSession = nil
        loopback.cancel()
    }

    func logout() {
        cancelLogin()
        refreshTask?.cancel()
        refreshTask = nil
        accessToken = nil
        expiry = .distantPast
        store.credentials = nil
    }

    /// Forces the next request to refresh, e.g. after a 401.
    func invalidateAccessToken() {
        accessToken = nil
        expiry = .distantPast
    }

    func validAccessToken() async throws -> String {
        if let accessToken, expiry.timeIntervalSinceNow > 60 { return accessToken }
        if let refreshTask { return try await refreshTask.value }
        guard let creds = store.credentials else { throw SpotifyError.notConnected }
        let task = Task { () throws -> String in
            let token = try await self.tokenRequest([
                "grant_type": "refresh_token",
                "refresh_token": creds.refreshToken,
                "client_id": creds.clientID,
            ])
            self.apply(token, clientID: creds.clientID)
            return token.access_token
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    // MARK: - Private

    private func webAuth(url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callback, error in
                if let callback {
                    cont.resume(returning: callback)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    cont.resume(throwing: CancellationError())
                } else {
                    cont.resume(throwing: error ?? SpotifyError.message("Spotify sign-in failed."))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            webSession = session
            if !session.start() {
                cont.resume(throwing: SpotifyError.message("Couldn't open the Spotify sign-in window."))
            }
        }
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
        let scope: String?
    }

    private struct OAuthError: Decodable {
        let error: String
        let error_description: String?
    }

    private func apply(_ token: TokenResponse, clientID: String) {
        accessToken = token.access_token
        expiry = Date().addingTimeInterval(TimeInterval(token.expires_in))
        var creds = store.credentials
        if let refresh = token.refresh_token {
            creds = .init(refreshToken: refresh, clientID: clientID, scope: token.scope ?? creds?.scope)
        } else if let scope = token.scope {
            creds?.scope = scope
        }
        store.credentials = creds
    }

    private func tokenRequest(_ form: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.formEncode(form).utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        }
        let oauth = try? JSONDecoder().decode(OAuthError.self, from: data)
        switch oauth?.error {
        case "invalid_grant" where form["grant_type"] == "refresh_token":
            store.credentials = nil
            throw SpotifyError.message("Your Spotify sign-in expired. Sign in again.")
        case "invalid_client":
            throw SpotifyError.message("Spotify didn't recognise this app's Client ID.")
        default:
            let detail = oauth?.error_description ?? oauth?.error ?? "HTTP \(status)"
            throw SpotifyError.message("Spotify sign-in failed: \(detail).")
        }
    }

    private static func formEncode(_ form: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
    }

    private static func randomURLSafe(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URL(Data(bytes))
    }

    private static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension SpotifyAuth: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            presentationWindow ?? NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } ?? NSWindow()
        }
    }
}
