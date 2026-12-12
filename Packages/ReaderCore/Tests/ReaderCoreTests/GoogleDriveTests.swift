import XCTest
@testable import ReaderCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Google Drive import (#163, docs/GOOGLE_DRIVE.md): configuration, PKCE, the authorization request with the
/// Picker, the redirect, token parsing and refresh, Drive requests and answers (fixtures in
/// Tests/Fixtures/GoogleDrive, written after the documented response shapes), and duplicate / update detection.
final class GoogleDriveTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/GoogleDrive")

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: Self.fixtures.appendingPathComponent(name))
    }

    private let config = GoogleDriveConfig(clientID: "123-abc.apps.googleusercontent.com", redirectScheme: nil)!

    private func query(_ url: URL) -> [String: String] {
        var out: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { out[item.name] = item.value }
        return out
    }

    private func form(_ request: URLRequest) -> [String: String] {
        var c = URLComponents()
        c.percentEncodedQuery = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        var out: [String: String] = [:]
        for item in c.queryItems ?? [] { out[item.name] = item.value }
        return out
    }

    // MARK: Configuration

    func testConfigFromBuildSettings() {
        XCTAssertEqual(config.redirectScheme, "com.googleusercontent.apps.123-abc")
        XCTAssertEqual(config.redirectURI, "com.googleusercontent.apps.123-abc:/oauth2redirect")
        let custom = GoogleDriveConfig(clientID: " 123-abc.apps.googleusercontent.com\n", redirectScheme: "com.example.folito")
        XCTAssertEqual(custom?.clientID, "123-abc.apps.googleusercontent.com")
        XCTAssertEqual(custom?.redirectScheme, "com.example.folito")
        // The unexpanded placeholder of an unconfigured scheme falls back to the reversed client ID.
        XCTAssertEqual(GoogleDriveConfig(clientID: "9.apps.googleusercontent.com", redirectScheme: "$(WR_GOOGLE_REDIRECT_SCHEME)")?
            .redirectScheme, "com.googleusercontent.apps.9")
    }

    func testUnconfiguredOrInvalidConfig() {
        XCTAssertNil(GoogleDriveConfig(clientID: nil, redirectScheme: nil))
        XCTAssertNil(GoogleDriveConfig(clientID: "", redirectScheme: ""))
        XCTAssertNil(GoogleDriveConfig(clientID: "$(WR_GOOGLE_CLIENT_ID)", redirectScheme: ""))
        XCTAssertNil(GoogleDriveConfig(clientID: "not-a-client-id", redirectScheme: ""))
        XCTAssertNil(GoogleDriveConfig(clientID: ".apps.googleusercontent.com", redirectScheme: ""))
        XCTAssertNil(GoogleDriveConfig(clientID: "1 2.apps.googleusercontent.com", redirectScheme: ""))
        XCTAssertNil(GoogleDriveConfig(clientID: "1.apps.googleusercontent.com", redirectScheme: "nodot"))
        XCTAssertNil(GoogleDriveConfig(clientID: "1.apps.googleusercontent.com", redirectScheme: "Com.Upper.case"))
        XCTAssertNil(GoogleDriveConfig(clientID: "1.apps.googleusercontent.com", redirectScheme: "https"))
    }

    // MARK: PKCE

    func testPKCEChallengeMatchesRFC7636() {
        // RFC 7636, appendix B.
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        XCTAssertEqual(pkce.challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testFreshVerifiersAreLongEnoughAndUnreserved() {
        let a = PKCE.make(), b = PKCE.make()
        XCTAssertNotEqual(a.verifier, b.verifier)
        XCTAssertEqual(a.verifier.count, 43)
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        XCTAssertTrue(a.verifier.unicodeScalars.allSatisfy(unreserved.contains))
        XCTAssertFalse(a.challenge.contains("="))
        XCTAssertEqual(PKCE.randomToken(bytes: 16).count, 22)
    }

    // MARK: Authorization request

    func testAuthorizationURLOpensThePickerWithDriveFileOnly() {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let url = GoogleOAuth.authorizationURL(config: config, pkce: pkce, state: "s+t/a=te")
        XCTAssertEqual(url.host, "accounts.google.com")
        XCTAssertEqual(url.path, "/o/oauth2/v2/auth")
        let q = query(url)
        XCTAssertEqual(q["client_id"], config.clientID)
        XCTAssertEqual(q["redirect_uri"], "com.googleusercontent.apps.123-abc:/oauth2redirect")
        XCTAssertEqual(q["response_type"], "code")
        XCTAssertEqual(q["scope"], "https://www.googleapis.com/auth/drive.file")
        XCTAssertEqual(q["code_challenge"], pkce.challenge)
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["state"], "s+t/a=te")
        XCTAssertEqual(q["access_type"], "offline")
        XCTAssertEqual(q["prompt"], "consent")
        XCTAssertEqual(q["trigger_onepick"], "true")
        XCTAssertEqual(q["allow_multiple"], "true")
        XCTAssertNil(q["allow_folder_selection"], "folders give no access to their files with drive.file")
        let types = q["mimetypes"]?.split(separator: ",").map(String.init) ?? []
        XCTAssertTrue(types.contains("application/epub+zip"))
        XCTAssertTrue(types.contains("application/octet-stream"))
        XCTAssertFalse(types.contains("application/pdf"))
        XCTAssertFalse(url.absoluteString.contains("drive.readonly"))
        // A literal "+" in the state must not turn into a space.
        XCTAssertTrue(url.absoluteString.contains("state=s%2Bt"))
    }

    // MARK: Redirect

    func testCallbackWithPickedFiles() throws {
        let url = URL(string: "com.googleusercontent.apps.123-abc:/oauth2redirect?state=xyz&code=4/0Ab-code&scope=https://www.googleapis.com/auth/drive.file&picked_file_ids=1AbC,1DeF_g-h,1AbC")!
        let callback = try GoogleAuthCallback.parse(url, expectedState: "xyz", config: config)
        XCTAssertEqual(callback.code, "4/0Ab-code")
        XCTAssertEqual(callback.pickedFileIDs, ["1AbC", "1DeF_g-h"])
    }

    func testCallbackFailures() {
        func error(_ s: String, state: String = "xyz") -> GoogleDriveError? {
            do { _ = try GoogleAuthCallback.parse(URL(string: s)!, expectedState: state, config: config); return nil } catch {
                return error as? GoogleDriveError
            }
        }
        let base = "com.googleusercontent.apps.123-abc:/oauth2redirect"
        XCTAssertEqual(error(base + "?error=access_denied&state=xyz"), .signInCancelled)
        XCTAssertEqual(error(base + "?error=invalid_request"), .signInFailed)
        XCTAssertEqual(error(base + "?code=c&state=other"), .signInFailed, "state mismatch")
        XCTAssertEqual(error(base + "?state=xyz"), .signInFailed, "no code")
        XCTAssertEqual(error("com.example.other:/oauth2redirect?code=c&state=xyz"), .signInFailed, "another scheme")
        // Ids that are not Drive ids are dropped (they would end up in a URL path).
        let odd = try? GoogleAuthCallback.parse(URL(string: base + "?code=c&state=xyz&picked_file_ids=..%2Fetc,ok_1")!,
                                                expectedState: "xyz", config: config)
        XCTAssertEqual(odd?.pickedFileIDs, ["ok_1"])
    }

    // MARK: Tokens

    func testTokenRequestsAreFormEncodedWithoutSecret() {
        let pkce = PKCE(verifier: "verifier-123")
        let exchange = GoogleOAuth.tokenRequest(code: "4/0A+b c", pkce: pkce, config: config)
        XCTAssertEqual(exchange.url, URL(string: "https://oauth2.googleapis.com/token"))
        XCTAssertEqual(exchange.httpMethod, "POST")
        XCTAssertEqual(exchange.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertEqual(form(exchange), ["code": "4/0A+b c", "client_id": config.clientID, "redirect_uri": config.redirectURI,
                                        "grant_type": "authorization_code", "code_verifier": "verifier-123"])
        XCTAssertTrue(String(decoding: exchange.httpBody!, as: UTF8.self).contains("code=4%2F0A%2Bb%20c"))
        let refresh = GoogleOAuth.refreshRequest(refreshToken: "1//r", config: config)
        XCTAssertEqual(form(refresh), ["client_id": config.clientID, "grant_type": "refresh_token", "refresh_token": "1//r"])
        XCTAssertNil(form(refresh)["client_secret"])
        let revoke = GoogleOAuth.revokeRequest(token: "1//r")
        XCTAssertEqual(revoke.url, URL(string: "https://oauth2.googleapis.com/revoke"))
        XCTAssertEqual(form(revoke), ["token": "1//r"])
    }

    func testTokenResponsesFromFixtures() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let exchange = try GoogleTokenResponse.parse(fixture("token-exchange.json"), status: 200)
        let tokens = GoogleTokens.from(exchange, now: now)
        XCTAssertEqual(tokens.accessToken, "ya29.a0-fixture-access-token")
        XCTAssertEqual(tokens.refreshToken, "1//0g-fixture-refresh-token")
        XCTAssertEqual(tokens.expiresAt, now.addingTimeInterval(3599))
        XCTAssertEqual(tokens.scope, GoogleOAuth.driveFileScope)
        XCTAssertFalse(tokens.needsRefresh(now: now))
        XCTAssertTrue(tokens.needsRefresh(now: now.addingTimeInterval(3540)), "a minute early")

        // A refresh answer has no refresh token: the previous one is kept.
        let refreshed = GoogleTokens.from(try GoogleTokenResponse.parse(fixture("token-refresh.json"), status: 200),
                                          now: now, previous: tokens)
        XCTAssertEqual(refreshed.accessToken, "ya29.a0-fixture-refreshed-token")
        XCTAssertEqual(refreshed.refreshToken, "1//0g-fixture-refresh-token")

        XCTAssertThrowsError(try GoogleTokenResponse.parse(fixture("token-invalid-grant.json"), status: 400)) {
            XCTAssertEqual($0 as? GoogleDriveError, .sessionExpired)
        }
        XCTAssertThrowsError(try GoogleTokenResponse.parse(Data("{\"error\":\"invalid_client\"}".utf8), status: 401)) {
            XCTAssertEqual($0 as? GoogleDriveError, .signInFailed)
        }
        XCTAssertThrowsError(try GoogleTokenResponse.parse(Data("oops".utf8), status: 503)) {
            XCTAssertEqual($0 as? GoogleDriveError, .server(status: 503))
        }
        XCTAssertThrowsError(try GoogleTokenResponse.parse(Data("{}".utf8), status: 200)) {
            XCTAssertEqual($0 as? GoogleDriveError, .invalidResponse)
        }
        XCTAssertThrowsError(try GoogleTokenResponse.parse(Data("{\"access_token\":\"a\",\"token_type\":\"mac\"}".utf8), status: 200))
    }

    func testTokensRoundTripAsJSON() throws {
        let tokens = GoogleTokens(accessToken: "a", refreshToken: "r", expiresAt: Date(timeIntervalSince1970: 5), scope: "s")
        XCTAssertEqual(try JSONDecoder().decode(GoogleTokens.self, from: JSONEncoder().encode(tokens)), tokens)
    }

    // MARK: Drive requests and answers

    func testDriveRequests() {
        let meta = GoogleDriveAPI.metadataURL(fileID: "1AbC_d-E")!
        XCTAssertEqual(meta.absoluteString,
                       "https://www.googleapis.com/drive/v3/files/1AbC_d-E?fields=id,name,mimeType,modifiedTime,size&supportsAllDrives=true")
        XCTAssertEqual(GoogleDriveAPI.downloadURL(fileID: "1AbC_d-E")!.absoluteString,
                       "https://www.googleapis.com/drive/v3/files/1AbC_d-E?alt=media&supportsAllDrives=true")
        XCTAssertNil(GoogleDriveAPI.metadataURL(fileID: "../about"))
        XCTAssertNil(GoogleDriveAPI.downloadURL(fileID: ""))
        let request = GoogleDriveAPI.request(meta, accessToken: "tok")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(request.httpMethod, "GET")
    }

    func testDriveMetadataFromFixtures() throws {
        let epub = try DriveFile.parse(fixture("file-epub.json"))
        XCTAssertEqual(epub, DriveFile(id: "1AbCdEfGhIjKlMnOpQrStUvWxYz012345", name: "Pride and Prejudice.epub",
                                       mimeType: "application/epub+zip", modifiedTime: "2026-11-03T10:15:42.123Z", size: 538214))
        XCTAssertEqual(DriveBookFiles.format(of: epub), .epub)

        let azw3 = try DriveFile.parse(fixture("file-azw3.json"))
        XCTAssertEqual(DriveBookFiles.format(of: azw3), .azw3, "by name, as Drive calls it octet-stream")

        let doc = try DriveFile.parse(fixture("file-gdoc.json"))
        XCTAssertNil(doc.size)
        XCTAssertTrue(doc.isGoogleWorkspaceType)
        XCTAssertNil(DriveBookFiles.format(of: doc))

        XCTAssertNil(DriveBookFiles.format(of: try DriveFile.parse(fixture("file-pdf.json"))))
        XCTAssertThrowsError(try DriveFile.parse(Data("{\"name\":\"x\"}".utf8)))
        XCTAssertThrowsError(try DriveFile.parse(fixture("error-404.json")))
        // Size as a number is read as well.
        XCTAssertEqual(try DriveFile.parse(Data("{\"id\":\"a1\",\"name\":\"b.txt\",\"size\":12}".utf8)).size, 12)
        // Encoded back the way Drive writes it.
        XCTAssertEqual(try JSONDecoder().decode(DriveFile.self, from: JSONEncoder().encode(epub)), epub)
    }

    func testDriveErrorsFromFixtures() throws {
        XCTAssertEqual(GoogleDriveAPI.error(status: 404, body: try fixture("error-404.json")), .notFound)
        XCTAssertEqual(GoogleDriveAPI.error(status: 403, body: try fixture("error-403-rate.json")), .rateLimited)
        XCTAssertEqual(GoogleDriveAPI.error(status: 403, body: try fixture("error-403-denied.json")), .accessDenied)
        XCTAssertEqual(GoogleDriveAPI.error(status: 429, body: Data()), .rateLimited)
        XCTAssertEqual(GoogleDriveAPI.error(status: 500, body: Data()), .server(status: 500))
    }

    func testFormatsAndFileNames() {
        func file(_ name: String, _ type: String = "application/octet-stream") -> DriveFile {
            DriveFile(id: "x1", name: name, mimeType: type, modifiedTime: nil, size: nil)
        }
        XCTAssertEqual(DriveBookFiles.format(of: file("a.kepub.epub")), .kepub)
        XCTAssertEqual(DriveBookFiles.format(of: file("a.fb2")), .fb2)
        XCTAssertEqual(DriveBookFiles.format(of: file("Notes", "text/plain")), .txt, "by MIME type when the name has no extension")
        XCTAssertNil(DriveBookFiles.format(of: file("Folder", "application/vnd.google-apps.folder")))
        XCTAssertNil(DriveBookFiles.format(of: file("a.epub"), supported: [.txt]))
        XCTAssertEqual(DriveBookFiles.fileName(for: file("a/b:c.epub"), format: .epub), "a b c.epub")
        XCTAssertEqual(DriveBookFiles.fileName(for: file("Notes"), format: .txt), "Notes.txt")
        XCTAssertEqual(DriveBookFiles.fileName(for: file("Kobo"), format: .kepub), "Kobo.kepub.epub")
        XCTAssertEqual(DriveBookFiles.fileName(for: file(" "), format: nil), "Book")
        let types = DriveBookFiles.pickerMimeTypes()
        XCTAssertEqual(types.count, Set(types).count, "no duplicates")
        for format in BookImporter.supportedFormats { XCTAssertTrue(types.contains(format.mediaTypes[0]), "\(format)") }
    }

    // MARK: Client (mock transport)

    final class MockTransport: GoogleHTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        var handler: (URLRequest) throws -> (Data, Int)
        private(set) var requests: [URLRequest] = []
        init(_ handler: @escaping (URLRequest) throws -> (Data, Int)) { self.handler = handler }
        func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
            lock.lock(); requests.append(request); let h = handler; lock.unlock()
            let (d, s) = try h(request)
            return (d, s)
        }
    }

    final class TokenSink: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [GoogleTokens?] = []
        func add(_ t: GoogleTokens?) { lock.lock(); values.append(t); lock.unlock() }
        var all: [GoogleTokens?] { lock.lock(); defer { lock.unlock() }; return values }
    }

    func testExchangeKeepsTokensAndReportsThem() async throws {
        let body = try fixture("token-exchange.json")
        let transport = MockTransport { _ in (body, 200) }
        let sink = TokenSink()
        let client = GoogleDriveClient(config: config, transport: transport, onTokensChanged: { sink.add($0) })
        let isSignedInBefore = await client.isSignedIn
        XCTAssertFalse(isSignedInBefore)
        let tokens = try await client.exchange(code: "c", pkce: PKCE(verifier: "v"))
        XCTAssertEqual(tokens.refreshToken, "1//0g-fixture-refresh-token")
        XCTAssertEqual(sink.all.count, 1)
        let token = try await client.validAccessToken()
        XCTAssertEqual(token, "ya29.a0-fixture-access-token")
        XCTAssertEqual(transport.requests.count, 1, "a fresh token is not refreshed")
    }

    func testExpiredTokenIsRefreshedBeforeTheRequest() async throws {
        let refresh = try fixture("token-refresh.json"), meta = try fixture("file-epub.json")
        let transport = MockTransport { request in
            if request.url == GoogleOAuth.tokenEndpoint { return (refresh, 200) }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer ya29.a0-fixture-refreshed-token")
            return (meta, 200)
        }
        let expired = GoogleTokens(accessToken: "old", refreshToken: "1//r", expiresAt: Date(timeIntervalSinceNow: -10))
        let sink = TokenSink()
        let client = GoogleDriveClient(config: config, transport: transport, tokens: expired, onTokensChanged: { sink.add($0) })
        let file = try await client.metadata(fileID: "1AbCdEfGhIjKlMnOpQrStUvWxYz012345")
        XCTAssertEqual(file.name, "Pride and Prejudice.epub")
        XCTAssertEqual(transport.requests.map { $0.url?.host }, ["oauth2.googleapis.com", "www.googleapis.com"])
        XCTAssertEqual(sink.all.last??.refreshToken, "1//r")
    }

    func test401RefreshesOnceAndRetries() async throws {
        let refresh = try fixture("token-refresh.json")
        var driveCalls = 0
        let transport = MockTransport { request in
            if request.url == GoogleOAuth.tokenEndpoint { return (refresh, 200) }
            driveCalls += 1
            return driveCalls == 1 ? (Data(), 401) : (Data("EPUB".utf8), 200)
        }
        let tokens = GoogleTokens(accessToken: "a", refreshToken: "r", expiresAt: Date(timeIntervalSinceNow: 3600))
        let client = GoogleDriveClient(config: config, transport: transport, tokens: tokens)
        let file = DriveFile(id: "f1", name: "a.epub", mimeType: "application/epub+zip", modifiedTime: nil, size: 4)
        let data = try await client.download(file)
        XCTAssertEqual(data, Data("EPUB".utf8))
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertEqual(transport.requests.last?.url?.absoluteString,
                       "https://www.googleapis.com/drive/v3/files/f1?alt=media&supportsAllDrives=true")
    }

    func testRevokedRefreshTokenSignsOut() async throws {
        let invalid = try fixture("token-invalid-grant.json")
        let transport = MockTransport { _ in (invalid, 400) }
        let sink = TokenSink()
        let expired = GoogleTokens(accessToken: "old", refreshToken: "r", expiresAt: .distantPast)
        let client = GoogleDriveClient(config: config, transport: transport, tokens: expired, onTokensChanged: { sink.add($0) })
        do {
            _ = try await client.metadata(fileID: "f1")
            XCTFail("expected sessionExpired")
        } catch {
            XCTAssertEqual(error as? GoogleDriveError, .sessionExpired)
        }
        let signedIn = await client.isSignedIn
        XCTAssertFalse(signedIn)
        XCTAssertEqual(sink.all.count, 1)
        XCTAssertNil(sink.all[0])
    }

    func testDriveErrorsAndLimits() async throws {
        let notFound = try fixture("error-404.json")
        let transport = MockTransport { _ in (notFound, 404) }
        let tokens = GoogleTokens(accessToken: "a", refreshToken: "r", expiresAt: Date(timeIntervalSinceNow: 3600))
        let client = GoogleDriveClient(config: config, transport: transport, tokens: tokens)
        do { _ = try await client.metadata(fileID: "f1"); XCTFail() } catch {
            XCTAssertEqual(error as? GoogleDriveError, .notFound)
        }
        let huge = DriveFile(id: "f2", name: "a.epub", mimeType: "", modifiedTime: nil, size: GoogleDriveClient.maxBookBytes + 1)
        do { _ = try await client.download(huge); XCTFail() } catch {
            XCTAssertEqual(error as? GoogleDriveError, .tooLarge)
        }
        XCTAssertEqual(transport.requests.count, 1, "a file that is too large is not downloaded")
        let unsigned = GoogleDriveClient(config: config, transport: transport)
        do { _ = try await unsigned.metadata(fileID: "f1"); XCTFail() } catch {
            XCTAssertEqual(error as? GoogleDriveError, .notSignedIn)
        }
    }

    func testSignOutRevokesAndForgetsEvenOffline() async throws {
        let transport = MockTransport { _ in throw GoogleDriveError.offline }
        let sink = TokenSink()
        let tokens = GoogleTokens(accessToken: "a", refreshToken: "1//r", expiresAt: Date(timeIntervalSinceNow: 3600))
        let client = GoogleDriveClient(config: config, transport: transport, tokens: tokens, onTokensChanged: { sink.add($0) })
        await client.signOut()
        let signedIn = await client.isSignedIn
        XCTAssertFalse(signedIn)
        XCTAssertEqual(transport.requests.first?.url, GoogleOAuth.revokeEndpoint)
        XCTAssertEqual(form(transport.requests[0])["token"], "1//r", "the refresh token is revoked")
        XCTAssertEqual(sink.all.count, 1)
    }

    func testNothingIsContactedUnasked() async {
        let transport = MockTransport { _ in XCTFail("unexpected request"); return (Data(), 500) }
        let client = GoogleDriveClient(config: config, transport: transport,
                                       tokens: GoogleTokens(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture))
        let log = await client.requestLog
        XCTAssertTrue(log.isEmpty)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    // MARK: Duplicates and updates

    func testLedgerDetectsDuplicatesAndChanges() {
        var ledger = DriveImportLedger()
        let v1 = DriveFile(id: "f1", name: "A.epub", mimeType: "application/epub+zip", modifiedTime: "2026-01-01T00:00:00.000Z", size: 10)
        XCTAssertEqual(ledger.status(of: v1, libraryHashes: []), .new)
        ledger.record(v1, documentHash: "h1", at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(ledger.status(of: v1, libraryHashes: ["h1"]), .unchanged(documentHash: "h1"))
        // The book was deleted from the library: picking the file imports it again.
        XCTAssertEqual(ledger.status(of: v1, libraryHashes: ["other"]), .new)

        let edited = DriveFile(id: "f1", name: "A.epub", mimeType: "application/epub+zip", modifiedTime: "2026-02-01T00:00:00.000Z", size: 10)
        XCTAssertEqual(ledger.status(of: edited, libraryHashes: ["h1"]), .changed(documentHash: "h1"))
        let resized = DriveFile(id: "f1", name: "A.epub", mimeType: "application/epub+zip", modifiedTime: v1.modifiedTime, size: 11)
        XCTAssertEqual(ledger.status(of: resized, libraryHashes: ["h1"]), .changed(documentHash: "h1"))
        let renamed = DriveFile(id: "f1", name: "B.epub", mimeType: "application/epub+zip", modifiedTime: v1.modifiedTime, size: 10)
        XCTAssertEqual(ledger.status(of: renamed, libraryHashes: ["h1"]), .unchanged(documentHash: "h1"),
                       "a rename changes modifiedTime in Drive; here it did not, so nothing to update")

        // Updating makes a new book.
        ledger.record(edited, documentHash: "h2")
        ledger.replaceBook("h1", with: "h2")
        XCTAssertEqual(ledger.status(of: edited, libraryHashes: ["h2"]), .unchanged(documentHash: "h2"))
    }

    func testLedgerPruneListAndPersistence() {
        var ledger = DriveImportLedger()
        func f(_ id: String, _ name: String) -> DriveFile { DriveFile(id: id, name: name, mimeType: "", modifiedTime: "t", size: nil) }
        ledger.record(f("f1", "beta.epub"), documentHash: "h1")
        ledger.record(f("f2", "Alpha.epub"), documentHash: "h2")
        ledger.record(f("f3", "gone.epub"), documentHash: "h3")
        XCTAssertEqual(ledger.records(inLibrary: ["h1", "h2"]).map(\.fileID), ["f2", "f1"])
        let data = try? ledger.encoded()
        XCTAssertEqual(DriveImportLedger.decode(data), ledger)
        XCTAssertEqual(DriveImportLedger.decode(nil), DriveImportLedger())
        XCTAssertEqual(DriveImportLedger.decode(Data("garbage".utf8)), DriveImportLedger())
        XCTAssertEqual(ledger.prune(keeping: ["h1", "h2"]), 1)
        XCTAssertEqual(ledger.records.count, 2)
        ledger.removeAll()
        XCTAssertTrue(ledger.records.isEmpty)
    }
}
