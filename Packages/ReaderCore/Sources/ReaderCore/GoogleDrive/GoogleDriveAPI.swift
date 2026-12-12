import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Drive API v3 requests and answers for the Google Drive import (#163, docs/GOOGLE_DRIVE.md).
// Reference: https://developers.google.com/workspace/drive/api/reference/rest/v3/files/get

/// Why a Google Drive step failed. The app turns these into messages (`UserFacingError`).
public enum GoogleDriveError: Error, Equatable, Sendable {
    /// This build has no OAuth client ID (Config/Base.xcconfig).
    case notConfigured
    /// No tokens: the user has not chosen books yet, or signed out.
    case notSignedIn
    /// The user closed the sign-in or the Picker, or declined access.
    case signInCancelled
    /// Google refused the sign-in (wrong redirect, state mismatch, refused code, ...).
    case signInFailed
    /// The refresh token was revoked or expired (`invalid_grant`): the user signs in again.
    case sessionExpired
    /// No connection, or the request timed out.
    case offline
    /// The file is gone, in the trash of another owner, or Folito no longer has access to it.
    case notFound
    /// 403 without a rate limit: the account may not read the file.
    case accessDenied
    /// 429, or 403 with a rate-limit reason.
    case rateLimited
    case server(status: Int)
    /// An answer that is not what the API documents.
    case invalidResponse
    /// Bigger than `GoogleDriveClient.maxBookBytes`.
    case tooLarge
}

/// A Drive file's metadata, as requested with `fields=id,name,mimeType,modifiedTime,size`.
public struct DriveFile: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let mimeType: String
    /// RFC 3339, exactly as Drive sent it (compared as text: Drive always writes it the same way).
    public let modifiedTime: String?
    /// Bytes; Drive sends it as a string, and not at all for Google Docs, Sheets, ...
    public let size: Int64?

    public init(id: String, name: String, mimeType: String, modifiedTime: String?, size: Int64?) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.modifiedTime = modifiedTime
        self.size = size
    }

    private enum CodingKeys: String, CodingKey { case id, name, mimeType, modifiedTime, size }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType) ?? ""
        modifiedTime = try c.decodeIfPresent(String.self, forKey: .modifiedTime)
        if let text = try? c.decodeIfPresent(String.self, forKey: .size) {
            size = Int64(text)
        } else {
            size = try? c.decodeIfPresent(Int64.self, forKey: .size)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(mimeType, forKey: .mimeType)
        try c.encodeIfPresent(modifiedTime, forKey: .modifiedTime)
        try c.encodeIfPresent(size.map(String.init), forKey: .size)
    }

    /// Drive file ids are letters, digits, `-` and `_`. Anything else is refused before it reaches a URL path.
    public static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 200
            && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }
    }

    /// Google Docs, Sheets, folders, shortcuts, ...: they have no file content to download.
    public var isGoogleWorkspaceType: Bool { mimeType.hasPrefix("application/vnd.google-apps.") }
    public var isFolder: Bool { mimeType == "application/vnd.google-apps.folder" }

    /// Parses `files.get` metadata.
    public static func parse(_ data: Data) throws -> DriveFile {
        guard let file = try? JSONDecoder().decode(DriveFile.self, from: data), isValidID(file.id) else {
            throw GoogleDriveError.invalidResponse
        }
        return file
    }
}

/// Which picked files are books Folito can import.
public enum DriveBookFiles {
    /// The format of a picked file, if Folito imports it: by the file name first, else Drive's MIME type. Only a
    /// hint, as for any import (the importer looks at the content). Nil for folders, Google Docs and other files.
    public static func format(of file: DriveFile, supported: Set<BookFormat> = BookImporter.supportedFormats) -> BookFormat? {
        guard !file.isGoogleWorkspaceType else { return nil }
        let format = BookFormat.fromFileName(file.name) ?? BookFormat.fromMediaType(file.mimeType)
        return format.flatMap { supported.contains($0) ? $0 : nil }
    }

    /// MIME types Drive gives files it does not recognize (and zipped books), so that FB2, FBZ, KEPUB, AZW3, TXTZ
    /// and HTMLZ files are listed too. The picked files are checked again by `format(of:)`.
    static let genericMimeTypes = ["application/octet-stream", "application/zip", "application/x-zip-compressed",
                                   "application/xml", "text/xml"]

    /// What the Picker lists: every MIME type of the supported formats, plus `genericMimeTypes`.
    public static func pickerMimeTypes(supported: Set<BookFormat> = BookImporter.supportedFormats) -> [String] {
        var seen = Set<String>()
        let types = BookFormat.allCases.filter { supported.contains($0) }.flatMap(\.mediaTypes) + genericMimeTypes
        return types.filter { seen.insert($0).inserted }
    }

    /// The name the import sees: the Drive name without characters a file name cannot hold, with the format's
    /// extension added when the name has none (the importer takes the extension as a hint).
    public static func fileName(for file: DriveFile, format: BookFormat?) -> String {
        var name = file.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>"))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "Book" }
        name = String(name.prefix(150))
        if let format, BookFormat.fromFileName(name) == nil {
            name += format == .kepub ? ".kepub.epub" : "." + format.fileExtension
        }
        return name
    }
}

public enum GoogleDriveAPI {
    public static let filesEndpoint = URL(string: "https://www.googleapis.com/drive/v3/files/")!
    public static let metadataFields = "id,name,mimeType,modifiedTime,size"

    /// `files.get` metadata. `supportsAllDrives` so files in shared drives can be picked too.
    public static func metadataURL(fileID: String) -> URL? {
        url(fileID, [URLQueryItem(name: "fields", value: metadataFields),
                     URLQueryItem(name: "supportsAllDrives", value: "true")])
    }

    /// `files.get?alt=media`: the file's bytes.
    public static func downloadURL(fileID: String) -> URL? {
        url(fileID, [URLQueryItem(name: "alt", value: "media"),
                     URLQueryItem(name: "supportsAllDrives", value: "true")])
    }

    private static func url(_ fileID: String, _ items: [URLQueryItem]) -> URL? {
        guard DriveFile.isValidID(fileID),
              var components = URLComponents(url: filesEndpoint.appendingPathComponent(fileID), resolvingAgainstBaseURL: false)
        else { return nil }
        components.queryItems = items
        return components.url
    }

    public static func request(_ url: URL, accessToken: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        return request
    }

    private struct ErrorBody: Decodable {
        struct Inner: Decodable {
            struct Reason: Decodable { let reason: String? }
            let code: Int?
            let errors: [Reason]?
        }
        let error: Inner?
    }

    /// The error for a non-2xx Drive answer (401 is handled by the client, which refreshes the token once).
    public static func error(status: Int, body: Data) -> GoogleDriveError {
        let reasons = (try? JSONDecoder().decode(ErrorBody.self, from: body))?.error?.errors?.compactMap(\.reason) ?? []
        switch status {
        case 401: return .sessionExpired
        case 404: return .notFound
        case 429: return .rateLimited
        case 403:
            if reasons.contains(where: { $0 == "rateLimitExceeded" || $0 == "userRateLimitExceeded" }) { return .rateLimited }
            return .accessDenied
        case 500...599: return .server(status: status)
        default: return .server(status: status)
        }
    }
}
