import XCTest
import ReaderCore
@testable import Folito

/// The Google Drive import on the iPhone (#163, docs/GOOGLE_DRIVE.md): picking files (a stub browser window that
/// answers with the redirect), importing them through the normal pipeline, recognizing a file picked again
/// (already in the library, or changed: *Update*), *Check for Updates* and sign-out. Google is a stub transport
/// (no network); the tokens go to an in-memory Keychain, the bookkeeping to throw-away defaults.
@MainActor
final class GoogleDriveStoreTests: XCTestCase {
    private final class StubGoogle: GoogleHTTPTransport, @unchecked Sendable {
        let lock = NSLock()
        /// Per file id: metadata and contents.
        var files: [String: (meta: DriveFile, data: Data)] = [:]
        private(set) var requests: [URLRequest] = []

        func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
            lock.withLock {
                requests.append(request)
                guard let url = request.url else { return (Data(), 400) }
                if url == GoogleOAuth.tokenEndpoint {
                    return (Data(#"{"access_token":"at","expires_in":3600,"refresh_token":"rt","token_type":"Bearer"}"#.utf8), 200)
                }
                if url == GoogleOAuth.revokeEndpoint { return (Data(), 200) }
                let id = url.lastPathComponent
                guard let file = files[id] else { return (Data(#"{"error":{"code":404}}"#.utf8), 404) }
                if url.query?.contains("alt=media") == true { return (file.data, 200) }
                return ((try? JSONEncoder().encode(file.meta)) ?? Data(), 200)
            }
        }

        var hosts: [String] { lock.withLock { requests.compactMap { $0.url?.host } } }
    }

    /// Answers the authorization request with a redirect carrying its state and `picked`.
    private final class StubBrowser: GoogleAuthPresenting {
        var picked: [String] = []
        var cancel = false
        private(set) var opened: [URL] = []

        func authenticate(url: URL, callbackScheme: String) async throws -> URL {
            opened.append(url)
            if cancel { throw GoogleDriveError.signInCancelled }
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
            var c = URLComponents()
            c.scheme = callbackScheme
            c.path = "/oauth2redirect"
            c.queryItems = [URLQueryItem(name: "state", value: state), URLQueryItem(name: "code", value: "4/code"),
                            URLQueryItem(name: "picked_file_ids", value: picked.joined(separator: ","))]
            return c.url!
        }
    }

    private let config = GoogleDriveConfig(clientID: "1-test.apps.googleusercontent.com", redirectScheme: nil)!
    private var root: URL!
    private var keychain = GoogleDriveStore.makeKeychain()
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("drive-\(UUID().uuidString)")
        keychain.memory = MemoryKeychain()
        defaults = UserDefaults(suiteName: "drive-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func text(_ title: String, _ body: String) -> Data {
        Data("\(title)\n\nChapter One\n\n\(body) It was a bright cold day in April, and the clocks were striking. The reader turned the page and kept reading.\n".utf8)
    }

    private func file(_ id: String, _ name: String, modified: String = "2026-01-01T00:00:00.000Z", size: Int64 = 100,
                      type: String = "text/plain") -> DriveFile {
        DriveFile(id: id, name: name, mimeType: type, modifiedTime: modified, size: size)
    }

    private func makeStore(_ google: StubGoogle, _ browser: StubBrowser, config: GoogleDriveConfig? = nil) -> GoogleDriveStore {
        GoogleDriveStore(config: config ?? self.config, defaults: defaults, keychain: keychain, transport: google, presenter: browser)
    }

    func testUnconfiguredBuildOffersNothingAndContactsNobody() async {
        let google = StubGoogle(), browser = StubBrowser()
        let store = GoogleDriveStore(config: nil, defaults: defaults, keychain: keychain, transport: google, presenter: browser)
        XCTAssertFalse(store.isAvailable)
        await store.chooseBooks(into: LibraryStore(rootDirectory: root))
        XCTAssertTrue(browser.opened.isEmpty)
        XCTAssertTrue(google.requests.isEmpty)
        XCTAssertNotNil(store.alert)
        XCTAssertNil(GoogleDriveStore.configFromBundle(Bundle(for: Self.self)), "the test bundle has no client ID")
    }

    func testOpeningContactsNothing() {
        let google = StubGoogle()
        let store = makeStore(google, StubBrowser())
        XCTAssertTrue(store.isAvailable)
        XCTAssertFalse(store.isSignedIn)
        XCTAssertTrue(google.requests.isEmpty)
    }

    func testChoosingImportsNewFilesAndRemembersThem() async throws {
        let google = StubGoogle(), browser = StubBrowser()
        google.files["f1"] = (file("f1", "The Clock.txt"), text("The Clock", "First version."))
        google.files["d1"] = (file("d1", "Notes", type: "application/vnd.google-apps.document"), Data())
        browser.picked = ["f1", "d1"]
        let library = LibraryStore(rootDirectory: root)
        let store = makeStore(google, browser)
        await store.chooseBooks(into: library)

        XCTAssertNil(store.alert)
        XCTAssertEqual(store.items.map(\.state), [.imported, .unsupported])
        XCTAssertEqual(library.entries.count, 1)
        let hash = try XCTUnwrap(library.entries.first?.documentHash)
        XCTAssertEqual(store.ledger.records["f1"]?.documentHash, hash)
        XCTAssertEqual(store.ledger.records["f1"]?.modifiedTime, "2026-01-01T00:00:00.000Z")
        XCTAssertTrue(store.isSignedIn)
        XCTAssertNotNil(keychain.get(account: GoogleDriveStore.tokensAccount), "tokens in the Keychain")
        XCTAssertNotNil(defaults.data(forKey: GoogleDriveStore.ledgerKey), "bookkeeping saved")
        // Only the drive.file scope, with the Picker.
        let opened = try XCTUnwrap(browser.opened.first?.absoluteString)
        XCTAssertTrue(opened.contains("trigger_onepick=true"))
        XCTAssertTrue(opened.contains("drive.file"))
        XCTAssertEqual(Set(google.hosts), ["oauth2.googleapis.com", "www.googleapis.com"])
        // The Google Doc was never downloaded.
        XCTAssertFalse(google.requests.contains { $0.url?.lastPathComponent == "d1" && $0.url?.query?.contains("alt=media") == true })
    }

    func testPickingAgainFindsDuplicatesAndUpdates() async throws {
        let google = StubGoogle(), browser = StubBrowser()
        google.files["f1"] = (file("f1", "The Clock.txt"), text("The Clock", "First version."))
        browser.picked = ["f1"]
        let library = LibraryStore(rootDirectory: root)
        let store = makeStore(google, browser)
        await store.chooseBooks(into: library)
        let first = try XCTUnwrap(library.entries.first?.documentHash)
        library.createCollection(named: "Favourites", books: [first])

        // Unchanged: already in the library, nothing downloaded.
        let downloadsBefore = google.requests.filter { $0.url?.query?.contains("alt=media") == true }.count
        await store.chooseBooks(into: library)
        XCTAssertEqual(store.items.map(\.state), [.alreadyInLibrary])
        XCTAssertEqual(google.requests.filter { $0.url?.query?.contains("alt=media") == true }.count, downloadsBefore)

        // Changed in Drive: Update is offered, and replaces the book.
        google.files["f1"] = (file("f1", "The Clock.txt", modified: "2026-03-01T00:00:00.000Z", size: 120),
                              text("The Clock", "Second, revised version with more words."))
        await store.chooseBooks(into: library)
        XCTAssertEqual(store.items.map(\.state), [.updateAvailable(documentHash: first)])
        XCTAssertEqual(library.entries.count, 1, "nothing replaced before Update")
        await store.update(store.items[0], in: library)
        XCTAssertEqual(store.items.map(\.state), [.updated])
        XCTAssertEqual(library.entries.count, 1)
        let second = try XCTUnwrap(library.entries.first?.documentHash)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(store.ledger.records["f1"]?.documentHash, second)
        XCTAssertEqual(store.ledger.records["f1"]?.modifiedTime, "2026-03-01T00:00:00.000Z")
        XCTAssertEqual(library.collections.collections.first?.books, [second], "the new version keeps the collection")

        // A deleted book is imported again when picked.
        library.delete(library.entries[0])
        await store.chooseBooks(into: library)
        XCTAssertEqual(store.items.map(\.state), [.imported])
    }

    func testCheckForUpdates() async throws {
        let google = StubGoogle(), browser = StubBrowser()
        google.files["f1"] = (file("f1", "A.txt"), text("A", "Alpha."))
        google.files["f2"] = (file("f2", "B.txt"), text("B", "Beta."))
        browser.picked = ["f1", "f2"]
        let library = LibraryStore(rootDirectory: root)
        let store = makeStore(google, browser)
        await store.chooseBooks(into: library)
        XCTAssertEqual(store.importedRecords(in: library).count, 2)

        google.files["f2"] = (file("f2", "B.txt", modified: "2026-05-01T00:00:00.000Z"), text("B", "Beta, revised."))
        google.files["f1"] = nil  // deleted in Drive
        let browserOpened = browser.opened.count
        await store.checkForUpdates(in: library)
        XCTAssertEqual(browser.opened.count, browserOpened, "no sign-in needed")
        XCTAssertEqual(store.items.first { $0.id == "f1" }?.state, .unavailable)
        guard case .updateAvailable = store.items.first(where: { $0.id == "f2" })?.state else {
            return XCTFail("f2 should offer Update")
        }
        XCTAssertEqual(library.entries.count, 2, "checking downloads nothing")
    }

    func testCancelledPickerShowsNoAlert() async {
        let google = StubGoogle(), browser = StubBrowser()
        browser.cancel = true
        let store = makeStore(google, browser)
        await store.chooseBooks(into: LibraryStore(rootDirectory: root))
        XCTAssertNil(store.alert)
        XCTAssertTrue(google.requests.isEmpty)
        XCTAssertEqual(store.activity, .idle)
    }

    func testSignOutRemovesTokensAndBookkeepingButNotBooks() async throws {
        let google = StubGoogle(), browser = StubBrowser()
        google.files["f1"] = (file("f1", "The Clock.txt"), text("The Clock", "First version."))
        browser.picked = ["f1"]
        let library = LibraryStore(rootDirectory: root)
        let store = makeStore(google, browser)
        await store.chooseBooks(into: library)
        XCTAssertEqual(library.entries.count, 1)

        await store.signOut()
        XCTAssertFalse(store.isSignedIn)
        XCTAssertNil(keychain.get(account: GoogleDriveStore.tokensAccount))
        XCTAssertTrue(store.ledger.records.isEmpty)
        XCTAssertTrue(DriveImportLedger.decode(defaults.data(forKey: GoogleDriveStore.ledgerKey)).records.isEmpty)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(library.entries.count, 1, "the imported book stays")
        XCTAssertEqual(google.requests.last?.url, GoogleOAuth.revokeEndpoint)
        // A new store (next launch) is signed out too.
        XCTAssertFalse(makeStore(google, browser).isSignedIn)
    }

    func testMessages() {
        XCTAssertTrue(GoogleDriveStore.stopsEverything(GoogleDriveError.offline))
        XCTAssertFalse(GoogleDriveStore.stopsEverything(GoogleDriveError.tooLarge))
        XCTAssertEqual(GoogleDriveStore.itemState(for: GoogleDriveError.notFound), .unavailable)
        for error: GoogleDriveError in [.notConfigured, .signInFailed, .sessionExpired, .offline, .rateLimited, .tooLarge,
                                        .accessDenied, .server(status: 500), .invalidResponse] {
            XCTAssertFalse(GoogleDriveStore.message(for: error).isEmpty)
        }
    }
}
