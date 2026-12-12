import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One HTTP request. The app uses `URLSessionGoogleTransport`; tests use a mock, so unit tests never touch the
/// network.
public protocol GoogleHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int)
}

/// An ephemeral `URLSession`: no cookies, no cache on disk, no credential storage. The only credential sent is the
/// `Authorization: Bearer` header `GoogleDriveClient` sets on Drive requests.
public struct URLSessionGoogleTransport: GoogleHTTPTransport {
    private let session: URLSession

    public init(timeout: TimeInterval = 60) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        session = URLSession(configuration: config)
    }

    public func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GoogleDriveError.invalidResponse }
            return (data, http.statusCode)
        } catch let error as GoogleDriveError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw GoogleDriveError.offline
        }
    }
}

/// Token exchange, refresh and revocation, and the two Drive calls the import needs (metadata and download).
/// Nothing here runs on its own: every request follows a user action (choosing books, *Update*, *Check for
/// Updates*, *Sign Out*). docs/GOOGLE_DRIVE.md, docs/PRIVACY_DATA_MAP.md.
public actor GoogleDriveClient {
    /// The same limit as catalog downloads.
    public static let maxBookBytes: Int64 = 200 * 1024 * 1024

    public let config: GoogleDriveConfig
    private let transport: GoogleHTTPTransport
    private var tokens: GoogleTokens?
    /// Called whenever the tokens change (new, refreshed, or nil after sign-out or an expired session), so the app
    /// keeps the Keychain in step.
    private let onTokensChanged: @Sendable (GoogleTokens?) -> Void
    private let now: @Sendable () -> Date
    /// Requests sent so far (tests check that nothing is contacted unasked). Addresses only, never headers or bodies.
    public private(set) var requestLog: [URL] = []

    public init(config: GoogleDriveConfig, transport: GoogleHTTPTransport = URLSessionGoogleTransport(),
                tokens: GoogleTokens? = nil, now: @escaping @Sendable () -> Date = { Date() },
                onTokensChanged: @escaping @Sendable (GoogleTokens?) -> Void = { _ in }) {
        self.config = config
        self.transport = transport
        self.tokens = tokens
        self.now = now
        self.onTokensChanged = onTokensChanged
    }

    public var isSignedIn: Bool { tokens != nil }
    public var currentTokens: GoogleTokens? { tokens }

    // MARK: Tokens

    /// Exchanges the authorization code from the redirect for tokens and keeps them. A new grant replaces the
    /// previous tokens; if Google sends no refresh token, the previous one is kept.
    @discardableResult
    public func exchange(code: String, pkce: PKCE) async throws -> GoogleTokens {
        let (data, status) = try await send(GoogleOAuth.tokenRequest(code: code, pkce: pkce, config: config))
        let response = try GoogleTokenResponse.parse(data, status: status)
        let new = GoogleTokens.from(response, now: now(), previous: tokens)
        set(new)
        return new
    }

    /// An access token that is valid for at least a minute, refreshed first if needed.
    public func validAccessToken() async throws -> String {
        guard let tokens else { throw GoogleDriveError.notSignedIn }
        if !tokens.needsRefresh(now: now()) { return tokens.accessToken }
        return try await refresh().accessToken
    }

    /// Refreshes the access token. `invalid_grant` forgets the tokens (the user signs in again).
    @discardableResult
    public func refresh() async throws -> GoogleTokens {
        guard let current = tokens else { throw GoogleDriveError.notSignedIn }
        guard let refreshToken = current.refreshToken else {
            set(nil)
            throw GoogleDriveError.sessionExpired
        }
        let (data, status) = try await send(GoogleOAuth.refreshRequest(refreshToken: refreshToken, config: config))
        do {
            let response = try GoogleTokenResponse.parse(data, status: status)
            let new = GoogleTokens.from(response, now: now(), previous: current)
            set(new)
            return new
        } catch GoogleDriveError.sessionExpired {
            set(nil)
            throw GoogleDriveError.sessionExpired
        }
    }

    /// Revokes the grant at Google (best effort: offline, the tokens are still forgotten) and forgets the tokens.
    public func signOut() async {
        let token = tokens?.refreshToken ?? tokens?.accessToken
        set(nil)
        if let token { _ = try? await send(GoogleOAuth.revokeRequest(token: token)) }
    }

    private func set(_ new: GoogleTokens?) {
        tokens = new
        onTokensChanged(new)
    }

    // MARK: Drive

    /// `files.get` metadata of a picked file.
    public func metadata(fileID: String) async throws -> DriveFile {
        guard let url = GoogleDriveAPI.metadataURL(fileID: fileID) else { throw GoogleDriveError.notFound }
        return try DriveFile.parse(try await authorizedGet(url))
    }

    /// The file's bytes (`alt=media`). Refuses files over `maxBookBytes` (by the size Drive reports and by what
    /// arrives).
    public func download(_ file: DriveFile) async throws -> Data {
        if let size = file.size, size > Self.maxBookBytes { throw GoogleDriveError.tooLarge }
        guard let url = GoogleDriveAPI.downloadURL(fileID: file.id) else { throw GoogleDriveError.notFound }
        let data = try await authorizedGet(url)
        if Int64(data.count) > Self.maxBookBytes { throw GoogleDriveError.tooLarge }
        return data
    }

    /// A GET with the access token; a 401 refreshes the token once and retries.
    private func authorizedGet(_ url: URL) async throws -> Data {
        var token = try await validAccessToken()
        for attempt in 0..<2 {
            let (data, status) = try await send(GoogleDriveAPI.request(url, accessToken: token))
            if (200..<300).contains(status) { return data }
            if status == 401, attempt == 0 {
                token = try await refresh().accessToken
                continue
            }
            throw GoogleDriveAPI.error(status: status, body: data)
        }
        throw GoogleDriveError.sessionExpired
    }

    private func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        if let url = request.url { requestLog.append(url) }
        return try await transport.send(request)
    }
}
