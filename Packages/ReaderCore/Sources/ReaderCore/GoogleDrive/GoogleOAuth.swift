import Foundation
import Crypto
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Google sign-in for the Google Drive import (#163, docs/GOOGLE_DRIVE.md): OAuth 2.0 for installed apps with PKCE,
// no Google SDK. The Picker is part of the same authorization request (`trigger_onepick=true`), so signing in and
// choosing files are one step in the system browser (ASWebAuthenticationSession on the iPhone).
//
// References:
// - https://developers.google.com/identity/protocols/oauth2/native-app (endpoints, PKCE, refresh, revoke)
// - https://developers.google.com/workspace/drive/picker/guides/desktop-mobile-picker (Picker parameters and
//   `picked_file_ids`)

/// The OAuth client the owner created in Google Cloud (an "iOS" client) and the URL scheme Google redirects to.
/// Both come from the build configuration (Config/Base.xcconfig, `WR_GOOGLE_CLIENT_ID` /
/// `WR_GOOGLE_REDIRECT_SCHEME`); a build without them has no Google Drive import.
public struct GoogleDriveConfig: Equatable, Sendable {
    public let clientID: String
    public let redirectScheme: String

    static let clientIDSuffix = ".apps.googleusercontent.com"

    /// Nil when the client ID is missing, still an unexpanded build setting (`$(...)`), or not a Google client ID,
    /// or when the scheme is not a valid custom scheme. An empty scheme means the iOS client's default: the
    /// reversed client ID (`com.googleusercontent.apps.<id>`).
    public init?(clientID: String?, redirectScheme: String?) {
        let id = (clientID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !id.contains("$("), id.hasSuffix(Self.clientIDSuffix),
              id.count > Self.clientIDSuffix.count,
              id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "." }) else {
            return nil
        }
        var scheme = (redirectScheme ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if scheme.isEmpty || scheme.contains("$(") {
            guard let reversed = Self.reversedClientID(id) else { return nil }
            scheme = reversed
        }
        guard Self.isValidScheme(scheme) else { return nil }
        self.clientID = id
        self.redirectScheme = scheme
    }

    /// `123-abc.apps.googleusercontent.com` -> `com.googleusercontent.apps.123-abc`: the redirect scheme Google
    /// gives an iOS OAuth client.
    public static func reversedClientID(_ clientID: String) -> String? {
        guard clientID.hasSuffix(clientIDSuffix) else { return nil }
        let prefix = String(clientID.dropLast(clientIDSuffix.count))
        guard !prefix.isEmpty else { return nil }
        return "com.googleusercontent.apps." + prefix
    }

    /// A custom URL scheme (RFC 3986) with a period, as Google requires for app redirects; lowercase only, since
    /// schemes compare case-insensitively and the callback is matched by its scheme.
    static func isValidScheme(_ scheme: String) -> Bool {
        guard let first = scheme.unicodeScalars.first, ("a"..."z").contains(first), scheme.contains(".") else { return false }
        return scheme.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || "+-.".unicodeScalars.contains($0) }
    }

    /// Where Google sends the browser back to: `<scheme>:/oauth2redirect`.
    public var redirectURI: String { redirectScheme + ":/oauth2redirect" }
}

/// Proof Key for Code Exchange (RFC 7636), method S256.
public struct PKCE: Equatable, Sendable {
    public let verifier: String
    public let challenge: String

    public init(verifier: String) {
        self.verifier = verifier
        self.challenge = Self.challenge(for: verifier)
    }

    /// A fresh verifier: 32 random bytes, base64url without padding (43 characters, inside RFC 7636's 43-128).
    public static func make() -> PKCE {
        PKCE(verifier: randomToken(bytes: 32))
    }

    /// BASE64URL(SHA256(ASCII(verifier))).
    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// Random bytes from the system generator, base64url without padding (also the `state` parameter).
    public static func randomToken(bytes count: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// What the Picker shows (query parameters of the authorization request).
public struct GooglePickerOptions: Equatable, Sendable {
    public var allowMultiple: Bool
    /// Only files of these MIME types are listed; empty lists every file.
    public var mimeTypes: [String]

    public init(allowMultiple: Bool = true, mimeTypes: [String] = DriveBookFiles.pickerMimeTypes()) {
        self.allowMultiple = allowMultiple
        self.mimeTypes = mimeTypes
    }
}

public enum GoogleOAuth {
    public static let authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    public static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    public static let revokeEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!
    /// The only scope Folito asks for: files the user picks (or that the app creates; it creates none). It is not
    /// a restricted scope, and the desktop/mobile Picker allows no other scope with it.
    public static let driveFileScope = "https://www.googleapis.com/auth/drive.file"

    /// The authorization request that also opens the Picker: `prompt=consent` and `trigger_onepick=true` are
    /// required for the Picker; `access_type=offline` asks for a refresh token (for *Check for Updates* later).
    public static func authorizationURL(config: GoogleDriveConfig, pkce: PKCE, state: String,
                                        picker: GooglePickerOptions = GooglePickerOptions()) -> URL {
        var items = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: driveFileScope),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "trigger_onepick", value: "true"),
        ]
        if picker.allowMultiple { items.append(URLQueryItem(name: "allow_multiple", value: "true")) }
        if !picker.mimeTypes.isEmpty { items.append(URLQueryItem(name: "mimetypes", value: picker.mimeTypes.joined(separator: ","))) }
        var components = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = items
        // `+` is a space in form-encoded query strings; Google reads it that way.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// The token request for the authorization code (no client secret: an iOS client is a public client).
    public static func tokenRequest(code: String, pkce: PKCE, config: GoogleDriveConfig) -> URLRequest {
        formPost(tokenEndpoint, [
            ("code", code),
            ("client_id", config.clientID),
            ("redirect_uri", config.redirectURI),
            ("grant_type", "authorization_code"),
            ("code_verifier", pkce.verifier),
        ])
    }

    public static func refreshRequest(refreshToken: String, config: GoogleDriveConfig) -> URLRequest {
        formPost(tokenEndpoint, [
            ("client_id", config.clientID),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
        ])
    }

    /// Revoking a refresh token (or an access token) ends the app's access to the account, including the files
    /// picked before.
    public static func revokeRequest(token: String) -> URLRequest {
        formPost(revokeEndpoint, [("token", token)])
    }

    static func formPost(_ url: URL, _ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(formEncode(fields).utf8)
        return request
    }

    /// application/x-www-form-urlencoded, with every reserved character escaped.
    static func formEncode(_ fields: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return fields.map { escape($0.0) + "=" + escape($0.1) }.joined(separator: "&")
    }
}

/// What came back to the redirect URI.
public struct GoogleAuthCallback: Equatable, Sendable {
    public let code: String
    /// The files picked in the Picker (`picked_file_ids`), in order, without duplicates. Empty when the user
    /// granted access without picking anything.
    public let pickedFileIDs: [String]

    /// Reads the redirect: checks that it is our redirect URI and that `state` matches, then takes `code` and
    /// `picked_file_ids`. `error=access_denied` (the user cancelled) is `GoogleDriveError.signInCancelled`.
    public static func parse(_ url: URL, expectedState: String, config: GoogleDriveConfig) throws -> GoogleAuthCallback {
        guard url.scheme?.lowercased() == config.redirectScheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw GoogleDriveError.signInFailed
        }
        var values: [String: String] = [:]
        for item in components.queryItems ?? [] where values[item.name] == nil { values[item.name] = item.value ?? "" }
        if let error = values["error"] {
            throw error == "access_denied" ? GoogleDriveError.signInCancelled : GoogleDriveError.signInFailed
        }
        guard values["state"] == expectedState else { throw GoogleDriveError.signInFailed }
        guard let code = values["code"], !code.isEmpty else { throw GoogleDriveError.signInFailed }
        var seen = Set<String>()
        let ids = (values["picked_file_ids"] ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { DriveFile.isValidID($0) && seen.insert($0).inserted }
        return GoogleAuthCallback(code: code, pickedFileIDs: ids)
    }
}

/// The tokens kept in the iPhone Keychain (never in a file, UserDefaults or on the watch).
public struct GoogleTokens: Codable, Equatable, Sendable {
    public var accessToken: String
    /// Missing only if Google did not send one; then the user picks files again when the access token expires.
    public var refreshToken: String?
    public var expiresAt: Date
    public var scope: String?

    public init(accessToken: String, refreshToken: String?, expiresAt: Date, scope: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
    }

    /// Refresh a minute early, so a request is never sent with a token that expires on the way.
    public func needsRefresh(now: Date = Date(), leeway: TimeInterval = 60) -> Bool {
        now.addingTimeInterval(leeway) >= expiresAt
    }

    /// The tokens of a token response. A refresh response has no refresh token: the previous one is kept.
    public static func from(_ response: GoogleTokenResponse, now: Date = Date(), previous: GoogleTokens? = nil) -> GoogleTokens {
        GoogleTokens(accessToken: response.accessToken,
                     refreshToken: response.refreshToken ?? previous?.refreshToken,
                     expiresAt: now.addingTimeInterval(TimeInterval(max(0, response.expiresIn))),
                     scope: response.scope ?? previous?.scope)
    }
}

/// The token endpoint's JSON answer.
public struct GoogleTokenResponse: Equatable, Sendable {
    public let accessToken: String
    public let expiresIn: Int
    public let refreshToken: String?
    public let scope: String?
    public let tokenType: String?

    private struct Raw: Decodable {
        let access_token: String?
        let expires_in: Int?
        let refresh_token: String?
        let scope: String?
        let token_type: String?
        let error: String?
    }

    /// Parses a token response. A 4xx answer with `invalid_grant` (the refresh token was revoked or expired, or
    /// the code was used) is `GoogleDriveError.sessionExpired`; other failures are `signInFailed` or a server error.
    public static func parse(_ data: Data, status: Int) throws -> GoogleTokenResponse {
        let raw = try? JSONDecoder().decode(Raw.self, from: data)
        guard (200..<300).contains(status) else {
            if raw?.error == "invalid_grant" { throw GoogleDriveError.sessionExpired }
            if status >= 500 { throw GoogleDriveError.server(status: status) }
            throw GoogleDriveError.signInFailed
        }
        guard let raw, let token = raw.access_token, !token.isEmpty else { throw GoogleDriveError.invalidResponse }
        if let type = raw.token_type, type.lowercased() != "bearer" { throw GoogleDriveError.invalidResponse }
        return GoogleTokenResponse(accessToken: token, expiresIn: raw.expires_in ?? 3600,
                                   refreshToken: raw.refresh_token, scope: raw.scope, tokenType: raw.token_type)
    }
}
