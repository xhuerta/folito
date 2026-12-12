import Foundation
import AuthenticationServices
import Security
import UIKit
import ReaderCore

/// Opens Google's sign-in and file picker in a browser window and returns the URL Google redirected to.
@MainActor
protocol GoogleAuthPresenting: AnyObject {
    func authenticate(url: URL, callbackScheme: String) async throws -> URL
}

/// `ASWebAuthenticationSession`: Google's pages in a system browser window (Google refuses sign-in in an embedded
/// web view), sharing Safari's Google sign-in, so the user usually only picks files. The session catches the
/// redirect to the custom scheme itself; the app declares no URL type for it.
@MainActor
final class WebAuthenticationPresenter: NSObject, GoogleAuthPresenting, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callback, error in
                Task { @MainActor in self?.session = nil }
                if let callback {
                    continuation.resume(returning: callback)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: GoogleDriveError.signInCancelled)
                } else {
                    continuation.resume(throwing: GoogleDriveError.signInFailed)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                continuation.resume(throwing: GoogleDriveError.signInFailed)
            }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first ?? ASPresentationAnchor()
        }
    }
}

/// One file picked in Google Drive (or checked for updates), as the Google Drive screen lists it.
struct GoogleDriveItem: Identifiable, Equatable {
    enum State: Equatable {
        case waiting
        case downloading
        /// Added to the library now.
        case imported
        /// Replaced by its newer version now.
        case updated
        /// Picked again, unchanged: the book is already in the library.
        case alreadyInLibrary
        /// *Check for Updates*: unchanged.
        case upToDate
        /// Changed in Drive since it was imported: *Update* replaces the book `documentHash`.
        case updateAvailable(documentHash: String)
        /// Not a format Folito imports (or a folder, or a Google Doc).
        case unsupported
        /// Gone from Drive, or Folito no longer has access to it.
        case unavailable
        /// Downloading or importing failed; the message says why.
        case failed(String)
    }

    /// The Drive file id.
    let id: String
    var name: String
    var file: DriveFile?
    var state: State
}

/// The Google Drive import (#163, docs/GOOGLE_DRIVE.md): sign-in and the Picker (one step, in the browser), the
/// download of the picked files through the normal import, and the bookkeeping that recognizes a file picked again
/// (already in the library, or changed: *Update*).
///
/// Google is contacted only when the user chooses books, taps *Update* or *Check for Updates*, or signs out; never
/// when the app starts or the screen opens. Only the `drive.file` scope is asked for: Folito sees only the files the
/// user picks. The tokens are kept in the iPhone Keychain (this device only); the bookkeeping (Drive file id,
/// name, `modifiedTime`, size, book id) in the app's settings. Signing out revokes the grant at Google and deletes
/// both, never the imported books.
@MainActor
final class GoogleDriveStore: ObservableObject {
    enum Activity: Equatable {
        case idle
        /// The browser window (sign-in and Picker) is open, or the code is being exchanged.
        case choosing
        case importing
        case checking
    }

    let config: GoogleDriveConfig?
    @Published private(set) var isSignedIn = false
    @Published private(set) var items: [GoogleDriveItem] = []
    @Published private(set) var activity: Activity = .idle
    @Published private(set) var ledger: DriveImportLedger
    /// A failure of the whole step (sign-in, connection); failures of single files are shown in their rows.
    @Published var alert: UserFacingError?

    private var client: GoogleDriveClient?
    private let defaults: UserDefaults
    private let keychain: KeychainStore
    private let presenter: GoogleAuthPresenting

    nonisolated static let ledgerKey = "googleDrive.ledger"
    nonisolated static let keychainService = "com.xlahuerta.folito.google"
    nonisolated static let tokensAccount = "tokens"
    /// Info.plist keys, filled from `WR_GOOGLE_CLIENT_ID` / `WR_GOOGLE_REDIRECT_SCHEME` (project.yml).
    nonisolated static let clientIDKey = "FolitoGoogleClientID"
    nonisolated static let redirectSchemeKey = "FolitoGoogleRedirectScheme"

    /// The Keychain for the tokens: this device only, readable after the first unlock.
    nonisolated static func makeKeychain() -> KeychainStore {
        KeychainStore(service: keychainService, accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    /// The OAuth client of this build, or nil when the owner did not configure one.
    nonisolated static func configFromBundle(_ bundle: Bundle = .main) -> GoogleDriveConfig? {
        GoogleDriveConfig(clientID: bundle.object(forInfoDictionaryKey: clientIDKey) as? String,
                          redirectScheme: bundle.object(forInfoDictionaryKey: redirectSchemeKey) as? String)
    }

    init(config: GoogleDriveConfig? = GoogleDriveStore.configFromBundle(), defaults: UserDefaults = .standard,
         keychain: KeychainStore = GoogleDriveStore.makeKeychain(),
         transport: GoogleHTTPTransport = URLSessionGoogleTransport(),
         presenter: GoogleAuthPresenting? = nil) {
        self.config = config
        self.defaults = defaults
        self.keychain = keychain
        self.presenter = presenter ?? WebAuthenticationPresenter()
        ledger = DriveImportLedger.decode(defaults.data(forKey: Self.ledgerKey))
        guard let config else { return }
        let saved = keychain.get(account: Self.tokensAccount)
            .flatMap { try? JSONDecoder().decode(GoogleTokens.self, from: Data($0.utf8)) }
        isSignedIn = saved != nil
        let store = keychain
        client = GoogleDriveClient(config: config, transport: transport, tokens: saved, onTokensChanged: { [weak self] tokens in
            // Kept in step with the client's tokens, synchronously, so the Keychain never lags behind.
            GoogleDriveStore.persist(tokens, in: store)
            Task { @MainActor in self?.isSignedIn = tokens != nil }
        })
    }

    /// False when this build has no Google OAuth client: the Library does not offer Google Drive.
    var isAvailable: Bool { config != nil }
    var isBusy: Bool { activity != .idle }

    /// Books imported from Drive that are still in the library (what *Check for Updates* checks).
    func importedRecords(in library: LibraryStore) -> [DriveImportRecord] {
        ledger.records(inLibrary: Set(library.entries.map(\.documentHash)))
    }

    private nonisolated static func persist(_ tokens: GoogleTokens?, in keychain: KeychainStore) {
        guard let tokens else { keychain.remove(account: tokensAccount); return }
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        try? keychain.set(String(decoding: data, as: UTF8.self), account: tokensAccount)
    }

    // MARK: Choosing books

    /// Opens Google's sign-in with the Picker (multi-select, filtered to book formats), then adds the picked files:
    /// new ones are downloaded and imported, files already imported and unchanged are reported as such, and changed
    /// ones offer *Update*.
    func chooseBooks(into library: LibraryStore) async {
        guard let config, let client, !isBusy else {
            if config == nil { alert = Self.failure(GoogleDriveError.notConfigured, title: Self.openFailedTitle) }
            return
        }
        activity = .choosing
        defer { activity = .idle }
        let pkce = PKCE.make()
        let state = PKCE.randomToken(bytes: 16)
        let picked: [String]
        do {
            let url = GoogleOAuth.authorizationURL(config: config, pkce: pkce, state: state)
            let redirect = try await presenter.authenticate(url: url, callbackScheme: config.redirectScheme)
            let callback = try GoogleAuthCallback.parse(redirect, expectedState: state, config: config)
            try await client.exchange(code: callback.code, pkce: pkce)
            isSignedIn = true
            picked = callback.pickedFileIDs
        } catch {
            if (error as? GoogleDriveError) != .signInCancelled, !(error is CancellationError) {
                alert = Self.failure(error, title: Self.openFailedTitle)
            }
            return
        }
        guard !picked.isEmpty else {
            Announcer.announce(String(localized: "No books were chosen.",
                                      comment: "Google Drive: VoiceOver announcement when the user signed in but picked no files"))
            return
        }
        activity = .importing
        items = picked.map { GoogleDriveItem(id: $0, name: "", file: nil, state: .waiting) }
        let hashes = Set(library.entries.map(\.documentHash))
        for id in picked {
            do {
                let file = try await client.metadata(fileID: id)
                update(id) { $0.name = file.name; $0.file = file }
                guard DriveBookFiles.format(of: file) != nil else { update(id) { $0.state = .unsupported }; continue }
                switch ledger.status(of: file, libraryHashes: hashes) {
                case .unchanged: update(id) { $0.state = .alreadyInLibrary }
                case .changed(let hash): update(id) { $0.state = .updateAvailable(documentHash: hash) }
                case .new: await importFile(file, into: library, replacing: nil)
                }
            } catch {
                if Self.stopsEverything(error) {
                    alert = Self.failure(error, title: Self.openFailedTitle)
                    items.removeAll { $0.state == .waiting }
                    return
                }
                update(id) { $0.state = Self.itemState(for: error) }
            }
        }
    }

    /// *Update*: downloads the newer version and replaces the old book with it (`LibraryStore.replaceBook`).
    func update(_ item: GoogleDriveItem, in library: LibraryStore) async {
        guard !isBusy, let file = item.file, case .updateAvailable(let old) = item.state else { return }
        activity = .importing
        defer { activity = .idle }
        await importFile(file, into: library, replacing: old)
    }

    /// *Check for Updates*: reads the metadata of every book imported from Drive that is still in the library and
    /// lists them, offering *Update* for the changed ones. No download happens until the user taps *Update*.
    func checkForUpdates(in library: LibraryStore) async {
        guard let client, !isBusy else { return }
        let records = importedRecords(in: library)
        guard !records.isEmpty else { return }
        activity = .checking
        defer { activity = .idle }
        items = records.map { GoogleDriveItem(id: $0.fileID, name: $0.name, file: nil, state: .waiting) }
        let hashes = Set(library.entries.map(\.documentHash))
        var updates = 0
        for record in records {
            do {
                let file = try await client.metadata(fileID: record.fileID)
                switch ledger.status(of: file, libraryHashes: hashes) {
                case .changed(let hash):
                    updates += 1
                    update(record.fileID) { $0.name = file.name; $0.file = file; $0.state = .updateAvailable(documentHash: hash) }
                default:
                    update(record.fileID) { $0.name = file.name; $0.file = file; $0.state = .upToDate }
                }
            } catch {
                if Self.stopsEverything(error) {
                    alert = Self.failure(error, title: String(localized: "Couldn’t Check for Updates",
                                                              comment: "Google Drive: alert title when checking the imported books for newer versions failed"))
                    items = []
                    return
                }
                update(record.fileID) { $0.state = Self.itemState(for: error) }
            }
        }
        Announcer.announce(updates > 0
            ? String(localized: "Updates available.", comment: "Google Drive: VoiceOver announcement after Check for Updates found newer versions")
            : String(localized: "All books are up to date.", comment: "Google Drive: VoiceOver announcement after Check for Updates found nothing new"))
    }

    /// Revokes Folito's access at Google (best effort), deletes the tokens and the Drive bookkeeping. The imported
    /// books stay in the library.
    func signOut() async {
        await client?.signOut()
        keychain.remove(account: Self.tokensAccount)
        isSignedIn = false
        ledger.removeAll()
        saveLedger()
        items = []
        Announcer.announce(String(localized: "Signed out of Google Drive.",
                                  comment: "Google Drive: VoiceOver announcement after signing out"))
    }

    // MARK: Import

    private func importFile(_ file: DriveFile, into library: LibraryStore, replacing old: String?) async {
        guard let client else { return }
        update(file.id) { $0.state = .downloading }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            let data = try await client.download(file)
            let name = DriveBookFiles.fileName(for: file, format: DriveBookFiles.format(of: file))
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            let url = temp.appendingPathComponent(name)
            try data.write(to: url, options: .atomic)
            guard let entry = await library.importDownloaded(from: url, fileName: name) else {
                // The Library's own alert is behind this sheet: the row shows the problem instead.
                let message = library.importError?.message ?? Self.message(for: GoogleDriveError.invalidResponse)
                library.importError = nil
                update(file.id) { $0.state = .failed(message) }
                return
            }
            ledger.record(file, documentHash: entry.documentHash)
            if let old {
                ledger.replaceBook(old, with: entry.documentHash)
                library.replaceBook(old, with: entry.documentHash)
            }
            ledger.prune(keeping: Set(library.entries.map(\.documentHash)))
            saveLedger()
            update(file.id) { $0.state = old == nil ? .imported : .updated }
            Announcer.announce(old == nil
                ? String(localized: "Downloaded “\(entry.title)”.",
                         comment: "VoiceOver announcement after a book was downloaded (from Readest or a catalog); the placeholder is the title")
                : String(localized: "Updated “\(entry.title)”.",
                         comment: "Google Drive: VoiceOver announcement after a book was replaced by its newer version; the placeholder is the title"))
        } catch {
            if Self.stopsEverything(error) { alert = Self.failure(error, title: Self.openFailedTitle) }
            update(file.id) { $0.state = Self.itemState(for: error) }
        }
    }

    private func update(_ id: String, _ change: (inout GoogleDriveItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    private func saveLedger() {
        if let data = try? ledger.encoded() { defaults.set(data, forKey: Self.ledgerKey) }
    }

    // MARK: Messages

    static var openFailedTitle: String {
        String(localized: "Couldn’t Open Google Drive", comment: "Google Drive: alert title when signing in, picking or downloading failed")
    }

    /// Errors that end the whole step (no point trying the next file).
    nonisolated static func stopsEverything(_ error: Error) -> Bool {
        switch error as? GoogleDriveError {
        case .sessionExpired?, .notSignedIn?, .offline?, .rateLimited?, .signInFailed?, .notConfigured?: return true
        default: return false
        }
    }

    nonisolated static func itemState(for error: Error) -> GoogleDriveItem.State {
        if (error as? GoogleDriveError) == .notFound { return .unavailable }
        return .failed(message(for: error))
    }

    nonisolated static func failure(_ error: Error, title: String) -> UserFacingError {
        UserFacingError(title: title, message: message(for: error))
    }

    nonisolated static func message(for error: Error) -> String {
        switch error as? GoogleDriveError {
        case .notConfigured?:
            return String(localized: "This build of Folito isn’t set up to sign in to Google.",
                          comment: "Google Drive: the build has no Google OAuth client")
        case .signInFailed?, .signInCancelled?:
            return String(localized: "Google didn’t complete the sign-in. Try again.",
                          comment: "Google Drive: Google refused or did not finish the sign-in")
        case .sessionExpired?, .notSignedIn?:
            return String(localized: "Your Google sign-in has expired or was removed. Choose books in Google Drive again to sign in.",
                          comment: "Google Drive: the saved sign-in no longer works")
        case .offline?:
            return String(localized: "Folito couldn’t reach Google. Check your internet connection and try again.",
                          comment: "Google Drive: no connection")
        case .rateLimited?:
            return String(localized: "Google Drive is busy right now. Wait a moment and try again.",
                          comment: "Google Drive: rate limited")
        case .tooLarge?:
            return String(localized: "This file is too large to import.",
                          comment: "Google Drive: a picked file is bigger than Folito downloads")
        case .accessDenied?:
            return String(localized: "Folito isn’t allowed to read this file.",
                          comment: "Google Drive: the Drive API refused access to a picked file")
        case .notFound?:
            return String(localized: "No longer available in Google Drive",
                          comment: "Google Drive: status of a file that was deleted or is no longer shared with Folito")
        case .server?, .invalidResponse?, nil:
            return String(localized: "Google Drive isn’t responding as expected. Try again later.",
                          comment: "Google Drive: server error or unexpected answer")
        }
    }

    #if DEBUG
    /// UI testing only (`UITesting.makeGoogleDriveStore`): rows in every state, without contacting Google.
    func seedForUITesting(items: [GoogleDriveItem], records: [(DriveFile, String)]) {
        self.items = items
        for (file, hash) in records { ledger.record(file, documentHash: hash) }
    }
    #endif
}
