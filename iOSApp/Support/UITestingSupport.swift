import Foundation
import ReaderCore
import UIKit

/// Launch arguments used by the UI test target (FolitoUITests). Compiled into Debug builds only, so
/// a Release / App Store build has no test hooks at all.
///
/// - `-UITesting`: the library lives in a fresh temporary directory, so every launch starts empty and the
///   user's real library is never touched.
/// - `-UITestingSeedSampleBook` (implies `-UITesting`): also adds one small built-in sample book, so the
///   non-empty library can be audited.
/// - `-UITestingMockReadest` (with `-UITesting...`): Readest is signed in (in-memory Keychain and throw-away defaults)
///   and the Library shows a fixed, mocked Readest library (`MockReadestLibraryService`); no network.
///   `-UITestingReadestOffline` also shows the offline state.
/// - `-UITestingSimulateWatch` (App Store screenshots only): the Library behaves as if a paired, reachable
///   Apple Watch with Folito installed were there (`PhoneConnectivity`); nothing is sent anywhere. With
///   `-UITestingSeedCovers` the seeded books are then shown as already on the watch.
/// - `-UITestingSimulateTransfer` (with `-UITestingSimulateWatch -UITestingSeedCovers`): two of the seeded books
///   show as being sent to the watch, the sample book moving at 45 % and *Emma* waiting for the watch at 0 %
///   (`simulatedTransfers`). Not used by the App Store screenshots.
/// - `UITESTING_BOOK_TEXTS` (environment, with `-UITestingSeedCovers`): a folder of full public-domain texts
///   (`AppStoreBooks` in the UI test bundle) that the seeded books are built from, so the Library shows the
///   sizes of real books.
/// - `-UITestingMockCatalogs`: the OPDS client reads fixed feeds built in code (`FixtureOPDSTransport`) instead of the
///   network, and the Catalogs list has two added catalogs: "Home Library", signed in, and "Family Server", which asks
///   for a sign-in; throw-away defaults and an in-memory Keychain. docs/OPDS.md.
/// - `-UITestingSeedLargeLibrary` (implies `-UITesting`): the `-UITestingSeedCovers` books plus five more with
///   authors and series (eight in all, so the Library shows its search field, #114).
/// - `-UITestingSeedCollections` (with `-UITestingSeedCovers` or `-UITestingSeedLargeLibrary`): two collections
///   (#164), "To Read" with *Emma* and *The Gods of Mars*, and "Book Club" with *The Gods of Mars*. Without it
///   every UI-testing launch starts with no collections (they live next to the throw-away library).
/// - Any UI-testing launch keeps the Library's sort order and browse mode in throw-away defaults
///   (`libraryViewDefaults`), so a test that changes them never leaks into the next launch; pass
///   `-library.sort` / `-library.browse` to start in another one.
/// - `-UITestingShowOnboarding` (implies `-UITesting`): opens the welcome tour on launch. Every other UI-testing
///   launch skips it (`-UITestingSkipOnboarding` says so explicitly); see `OnboardingPolicy`.
enum UITesting {
    static let isolateArgument = "-UITesting"
    static let seedSampleBookArgument = "-UITestingSeedSampleBook"
    static let mockReadestArgument = "-UITestingMockReadest"
    static let readestOfflineArgument = "-UITestingReadestOffline"
    /// `-UITestingSeedCovers` (implies `-UITesting`): the sample book (no cover: placeholder) plus two books with
    /// generated covers and full details (series, description, publisher), for the covers screenshots.
    static let seedCoversArgument = "-UITestingSeedCovers"
    /// `-UITestingSeedLargeLibrary` (implies `-UITesting`): see the type comment.
    static let seedLargeLibraryArgument = "-UITestingSeedLargeLibrary"
    /// `-UITestingSeedCollections`: see the type comment.
    static let seedCollectionsArgument = "-UITestingSeedCollections"
    /// `-UITestingMockOnlineMetadata`: *Find Details Online* asks `MockOnlineMetadataProvider` instead of Open
    /// Library (no network). With `-UITestingOnlineMetadataSeveral` it offers three matches, with
    /// `-UITestingOnlineMetadataEmpty` none, with `-UITestingOnlineMetadataOffline` it fails as if offline.
    static let mockOnlineMetadataArgument = "-UITestingMockOnlineMetadata"
    /// `-UITestingSettingsBookDetailsOnly`: Settings shows only its *Book Details* section, so the accessibility
    /// audit sees those rows at the top of the screen at every text size (docs/ACCESSIBILITY.md).
    static let settingsBookDetailsOnlyArgument = "-UITestingSettingsBookDetailsOnly"
    static let simulateWatchArgument = "-UITestingSimulateWatch"
    static let mockCatalogsArgument = "-UITestingMockCatalogs"
    static let simulateTransferArgument = "-UITestingSimulateTransfer"
    /// `-UITestingSeedHighlights` (with `-UITestingSeedSampleBook`): the sample book has two highlights, one of them
    /// longer than the card shows, as if made on the watch (#165).
    static let seedHighlightsArgument = "-UITestingSeedHighlights"
    /// `-UITestingGoogleDrive`: the Google Drive import is available with a placeholder OAuth client and signed in
    /// (in-memory Keychain, throw-away defaults), and its screen lists one picked file in each state; nothing
    /// contacts Google (every request fails as if offline, and the browser window never opens). Every other
    /// UI-testing launch has no Google Drive at all, whatever the build's configuration (docs/GOOGLE_DRIVE.md).
    static let googleDriveArgument = "-UITestingGoogleDrive"
    /// The seeded *Emma* (`-UITestingSeedCovers`).
    static let emmaHash = "00000000000000000000000000e00a01"
    static let bookTextsEnvironment = "UITESTING_BOOK_TEXTS"

    #if DEBUG
    static var isActive: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains(isolateArgument) || args.contains(seedSampleBookArgument)
            || args.contains(OnboardingPolicy.showArgument) || args.contains(seedCoversArgument)
            || args.contains(seedLargeLibraryArgument) || args.contains(seedCollectionsArgument)
    }

    /// Where the Library keeps its sort order and browse mode: a throw-away suite in UI-testing launches, the
    /// standard defaults (nil) otherwise.
    static let libraryViewDefaults: UserDefaults? = isActive
        ? UserDefaults(suiteName: "uitesting-library-view-\(UUID().uuidString)") : nil

    /// Root directory for `LibraryStore`; nil means the normal Application Support location.
    static var libraryRoot: URL? {
        guard isActive else { return nil }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("UITesting-\(UUID().uuidString)", isDirectory: true)
    }

    @MainActor
    static func makeLibrary() -> LibraryStore {
        let store = LibraryStore(rootDirectory: libraryRoot)
        if ProcessInfo.processInfo.arguments.contains(seedSampleBookArgument) {
            try? store.addForUITesting(sampleBook, fileName: "sample.epub")
        }
        let args = ProcessInfo.processInfo.arguments
        if args.contains(seedCoversArgument) || args.contains(seedLargeLibraryArgument) {
            seedCovers(into: store)
        }
        if args.contains(seedLargeLibraryArgument) {
            seedLargeLibrary(into: store)
        }
        if args.contains(seedCollectionsArgument) {
            let mars = "00000000000000000000000000e00a02"
            store.createCollection(named: "To Read", books: [emmaHash, mars]) // i18n-ignore: UI-test fixture
            store.createCollection(named: "Book Club", books: [mars]) // i18n-ignore: UI-test fixture
        }
        return store
    }

    /// True when the iPhone should act as if a paired, reachable watch with the app installed were there.
    static var simulatesWatch: Bool { ProcessInfo.processInfo.arguments.contains(simulateWatchArgument) }

    /// Book transfers in flight on the simulated watch (`-UITestingSimulateTransfer`), by documentHash.
    static var simulatedTransfers: [String: WatchTransferProgress] {
        guard ProcessInfo.processInfo.arguments.contains(simulateTransferArgument) else { return [:] }
        return [sampleBook.documentHash: WatchTransferProgress(percent: 45, isWaiting: false),
                emmaHash: WatchTransferProgress(percent: 0, isWaiting: true)]
    }

    /// The reading progress the simulated watch reports (`UITESTING_APPSTORE_SEED`): the Library books' progress
    /// as the watch Library shows it, and the sample book part-read, so its details show a synced position.
    static var simulatedWatchProgress: [String: Double] {
        guard let seed = AppStoreSeed.current else { return [:] }
        var progress = [seed.sample.hash: 0.27]
        for book in seed.library { progress[book.hash] = book.read }
        return progress
    }

    /// Public-domain books with generated covers (no cover art ships in the app). With `UITESTING_BOOK_TEXTS`
    /// each book holds its full text (so its size is a real book's); otherwise one short paragraph.
    @MainActor
    private static func seedCovers(into store: LibraryStore) {
        if let seed = AppStoreSeed.current { return seedAppStore(seed, into: store) }
        let texts = ProcessInfo.processInfo.environment[bookTextsEnvironment].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let onWatch = simulatesWatch
        func fullText(_ name: String) -> String? {
            guard let url = texts?.appendingPathComponent(name + ".deflate"),
                  let data = try? (Data(contentsOf: url) as NSData).decompressed(using: .zlib) as Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        func book(_ hash: String, _ title: String, _ author: String, text name: String) -> ProcessedBook {
            let metadata = BookMetadata(title: title, authors: [author])
            if let text = fullText(name) {
                return bookFromText(text, metadata: metadata, hash: hash)
            }
            let text = "Chapter one." // i18n-ignore: UI-test fixture (Debug only)
            return ProcessedBook(metadata: metadata, documentHash: hash, metaHash: hash + "m",
                                 chapters: [Chapter(spineIndex: 1, title: nil, blocks: [
                                     Block(text: text, xpointer: "/body/DocFragment[1]/body/p", globalOffset: 0)])],
                                 totalCharacters: text.count)
        }
        var alice = sampleBook
        if let text = fullText("alice") {
            alice = bookFromText(text, metadata: sampleBook.metadata, hash: sampleBook.documentHash)
        }
        try? store.addForUITesting(alice, fileName: "sample.epub", sentToWatch: onWatch)
        let emma = book(emmaHash, "Emma", "Jane Austen", text: "emma") // i18n-ignore: UI-test fixture
        try? store.addForUITesting(emma, fileName: "emma.epub", coverPNG: generatedCover(.systemTeal),
                                   details: EPUBDetails(title: "Emma", creators: [BookCreator(name: "Jane Austen", role: "aut")], // i18n-ignore: UI-test fixture
                                                        publisher: "John Murray", year: 1815, language: "en"), // i18n-ignore: UI-test fixture
                                   sentToWatch: true)
        let mars = book("00000000000000000000000000e00a02", "The Gods of Mars", "Edgar Rice Burroughs", text: "mars") // i18n-ignore: UI-test fixture
        let blurb = "John Carter returns to Barsoom after ten years on Earth, only to find himself in the Valley Dor, the paradise every Martian hopes to reach at the end of life. It is a trap: the valley is ruled by plant men and great white apes, and the holy therns who guard it prey on the pilgrims who come there.\n\nWith Tars Tarkas at his side, Carter fights his way out and sets out to expose the false religion of Mars." // i18n-ignore: UI-test fixture
        try? store.addForUITesting(mars, fileName: "mars.epub", coverPNG: generatedCover(.systemOrange),
                                   details: EPUBDetails(title: "The Gods of Mars", // i18n-ignore: UI-test fixture
                                                        creators: [BookCreator(name: "Edgar Rice Burroughs", role: "aut")], // i18n-ignore: UI-test fixture
                                                        description: blurb, publisher: "A. C. McClurg", year: 1918, // i18n-ignore: UI-test fixture
                                                        language: "en", subjects: ["Science fiction"], // i18n-ignore: UI-test fixture
                                                        series: BookSeries(name: "Barsoom", index: 2)), // i18n-ignore: UI-test fixture
                                   sentToWatch: true)
    }

    /// Five more public-domain books for `-UITestingSeedLargeLibrary`: two more of Barsoom (so the series has
    /// books 1 to 3), a second Jane Austen, and two titles with accents, for searches that ignore them.
    @MainActor
    private static func seedLargeLibrary(into store: LibraryStore) {
        let books: [(hash: String, title: String, author: String, series: BookSeries?)] = [
            ("00000000000000000000000000e00b01", "A Princess of Mars", "Edgar Rice Burroughs", BookSeries(name: "Barsoom", index: 1)), // i18n-ignore: UI-test fixture
            ("00000000000000000000000000e00b02", "The Warlord of Mars", "Edgar Rice Burroughs", BookSeries(name: "Barsoom", index: 3)), // i18n-ignore: UI-test fixture
            ("00000000000000000000000000e00b03", "Persuasion", "Jane Austen", nil), // i18n-ignore: UI-test fixture
            ("00000000000000000000000000e00b04", "Les Misérables", "Victor Hugo", nil), // i18n-ignore: UI-test fixture
            ("00000000000000000000000000e00b05", "Vingt mille lieues sous les mers", "Jules Verne", nil), // i18n-ignore: UI-test fixture
        ]
        let colors: [UIColor] = [.systemRed, .systemBrown, .systemPurple, .systemIndigo, .systemBlue]
        for (book, color) in zip(books, colors) {
            let text = "Chapter one." // i18n-ignore: UI-test fixture (Debug only)
            let processed = ProcessedBook(metadata: BookMetadata(title: book.title, authors: [book.author]),
                                          documentHash: book.hash, metaHash: book.hash + "m",
                                          chapters: [Chapter(spineIndex: 1, title: nil, blocks: [
                                              Block(text: text, xpointer: "/body/DocFragment[1]/body/p", globalOffset: 0)])],
                                          totalCharacters: text.count)
            try? store.addForUITesting(processed, fileName: "\(book.hash).epub", coverPNG: generatedCover(color),
                                       details: EPUBDetails(title: book.title, creators: [BookCreator(name: book.author, role: "aut")],
                                                            series: book.series))
        }
    }

    /// The App Store Library of one language (`UITESTING_APPSTORE_SEED`): the language's sample book on top, with
    /// its details, and three more public-domain titles with generated covers. Their text is the English full text
    /// named in the seed when `UITESTING_BOOK_TEXTS` has it, else the sample text repeated, so the sizes look like
    /// books'. Every book shows as on the watch with `-UITestingSimulateWatch`.
    @MainActor
    private static func seedAppStore(_ seed: AppStoreSeed, into store: LibraryStore) {
        let texts = ProcessInfo.processInfo.environment[bookTextsEnvironment].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let onWatch = simulatesWatch
        // Oldest first: the Library lists the newest on top.
        for b in seed.library.reversed() {
            let metadata = BookMetadata(title: b.title, authors: [b.author], language: seed.sample.language)
            var book = seed.sampleBook(hash: b.hash, title: b.title, author: b.author, times: b.repeats)
            if let name = b.text, let url = texts?.appendingPathComponent(name + ".deflate"),
               let data = try? (Data(contentsOf: url) as NSData).decompressed(using: .zlib) as Data,
               let text = String(data: data, encoding: .utf8) {
                book = bookFromText(text, metadata: metadata, hash: b.hash)
            }
            let color = UIColor(red: CGFloat((b.color >> 16) & 0xFF) / 255, green: CGFloat((b.color >> 8) & 0xFF) / 255,
                                blue: CGFloat(b.color & 0xFF) / 255, alpha: 1)
            try? store.addForUITesting(book, fileName: "\(b.hash).epub", coverPNG: generatedCover(color),
                                       details: EPUBDetails(title: b.title, creators: [BookCreator(name: b.author, role: "aut")],
                                                            language: seed.sample.language),
                                       sentToWatch: onWatch)
        }
        let sample = seed.sample
        try? store.addForUITesting(seed.sampleBook(), fileName: "sample.epub",
                                   details: EPUBDetails(title: sample.title, creators: [BookCreator(name: sample.author, role: "aut")],
                                                        year: sample.year, language: sample.language),
                                   sentToWatch: onWatch)
    }

    /// A book from a plain text: one paragraph per line, `# ` lines are headings, and every `# CHAPTER` heading
    /// starts a new chapter (a `# VOLUME` heading stays at the top of the chapter that follows it).
    static func bookFromText(_ text: String, metadata: BookMetadata, hash: String) -> ProcessedBook {
        var chapters: [Chapter] = []
        var blocks: [Block] = []
        var offset = 0
        func flush() {
            guard blocks.contains(where: { $0.style == .paragraph }) else { return }
            let title = blocks.last(where: { $0.style != .paragraph })?.text
            chapters.append(Chapter(spineIndex: chapters.count + 1, title: title, blocks: blocks))
            blocks = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var paragraph = String(line)
            var style = BlockStyle.paragraph
            if paragraph.hasPrefix("# ") {
                paragraph.removeFirst(2)
                style = .heading1
                if paragraph.hasPrefix("CHAPTER") || paragraph.hasPrefix("VOLUME") { flush() } // i18n-ignore: fixture markup
            }
            let tag = style == .paragraph ? "p" : "h1"
            blocks.append(Block(text: paragraph, style: style,
                                xpointer: "/body/DocFragment[\(chapters.count + 1)]/body/\(tag)[\(blocks.count + 1)]",
                                globalOffset: offset))
            offset += paragraph.count
        }
        flush()
        return ProcessedBook(metadata: metadata, documentHash: hash, metaHash: hash + "m",
                             chapters: chapters, totalCharacters: offset)
    }

    /// A simple, recognisable cover: a colour field with two "title" bars and a disc.
    static func generatedCover(_ color: UIColor) -> Data? {
        UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300)).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
            UIColor.black.withAlphaComponent(0.25).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 40, y: 130, width: 120, height: 120))
            UIColor.white.withAlphaComponent(0.9).setFill()
            ctx.fill(CGRect(x: 24, y: 36, width: 152, height: 16))
            ctx.fill(CGRect(x: 24, y: 64, width: 100, height: 12))
        }.pngData()
    }

    private static var mockReadest: Bool { ProcessInfo.processInfo.arguments.contains(mockReadestArgument) }

    /// Readest signed in, in a throw-away Keychain service and defaults suite, when mocking Readest.
    @MainActor
    static func makeSyncSettings() -> SyncSettings {
        guard mockReadest else { return SyncSettings() }
        let keychain = KeychainStore(service: "com.xlahuerta.folito.uitesting", memory: MemoryKeychain())
        let suite = "uitesting-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let key = ReadestConnectorFactory.Key.self
        let session = ReadestSession(accessToken: "ui-test", refreshToken: "ui-test", expiresAt: .distantFuture,
                                     lifetime: 3600, userID: "00000000-0000-0000-0000-000000000000",
                                     email: "reader@example.com") // i18n-ignore: UI-test fixture (Debug only)
        try? keychain.set("reader@example.com", account: key.email) // i18n-ignore: UI-test fixture
        try? keychain.set(session.jsonString(), account: key.session)
        try? keychain.set(session.jsonString(), account: SyncSettings.librarySessionAccount)
        defaults.set(ReadestConnectorFactory.id, forKey: SyncSettings.connectorKey)
        return SyncSettings(keychain: keychain, defaults: defaults)
    }

    @MainActor
    static func makeReadestLibrary() -> ReadestLibraryModel {
        guard mockReadest else { return ReadestLibraryModel(rootDirectory: libraryRoot) }
        let offline = ProcessInfo.processInfo.arguments.contains(readestOfflineArgument)
        return ReadestLibraryModel(defaults: UserDefaults(suiteName: "uitesting-readest-\(UUID().uuidString)") ?? .standard,
                                   rootDirectory: libraryRoot, fixedService: MockReadestLibraryService(),
                                   forceOffline: offline, monitorNetwork: false)
    }

    /// Dictionaries live next to the isolated library when UI testing (none installed).
    @MainActor
    static func makeDictionaryManager() -> DictionaryManager {
        DictionaryManager(rootDirectory: libraryRoot)
    }

    /// The online lookup, with a mocked provider and throw-away defaults (the setting starts off) when asked.
    @MainActor
    static func makeOnlineMetadata() -> OnlineMetadataModel {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains(mockOnlineMetadataArgument) else {
            return isActive ? OnlineMetadataModel(defaults: UserDefaults(suiteName: "uitesting-online-\(UUID().uuidString)") ?? .standard)
                            : OnlineMetadataModel()
        }
        let mode: MockOnlineMetadataProvider.Mode = args.contains("-UITestingOnlineMetadataOffline") ? .offline
            : args.contains("-UITestingOnlineMetadataEmpty") ? .empty
            : args.contains("-UITestingOnlineMetadataSeveral") ? .several : .one
        return OnlineMetadataModel(provider: MockOnlineMetadataProvider(mode: mode),
                                   defaults: UserDefaults(suiteName: "uitesting-online-\(UUID().uuidString)") ?? .standard)
    }

    /// The Catalogs list and client. With `-UITestingMockCatalogs` every request is answered by
    /// `FixtureOPDSTransport` (no network) and two added catalogs are listed, the first with a saved sign-in; any
    /// UI-testing launch keeps the added catalogs in throw-away defaults and their sign-ins in memory.
    @MainActor
    static func makeCatalogStore() -> CatalogStore {
        let args = ProcessInfo.processInfo.arguments
        let mock = args.contains(mockCatalogsArgument)
        guard isActive || mock else { return CatalogStore() }
        let defaults = UserDefaults(suiteName: "uitesting-catalogs-\(UUID().uuidString)") ?? .standard
        var keychain = CatalogStore.makeKeychain()
        keychain.memory = MemoryKeychain()
        if mock, let data = try? JSONEncoder().encode([FixtureOPDSTransport.homeCatalog, FixtureOPDSTransport.familyCatalog]) {
            defaults.set(data, forKey: CatalogStore.customKey)
            if let origin = OPDSOrigin(FixtureOPDSTransport.homeCatalog.url),
               let json = try? JSONEncoder().encode(FixtureOPDSTransport.credentials) {
                try? keychain.set(String(decoding: json, as: UTF8.self), account: origin.description)
            }
        }
        return CatalogStore(client: mock ? OPDSClient(transport: FixtureOPDSTransport()) : OPDSClient(), defaults: defaults,
                            keychain: keychain)
    }

    @MainActor
    static func makeGoogleDriveStore() -> GoogleDriveStore {
        let args = ProcessInfo.processInfo.arguments
        let mock = args.contains(googleDriveArgument)
        guard isActive || mock else { return GoogleDriveStore() }
        guard mock else { return GoogleDriveStore(config: nil) }
        let defaults = UserDefaults(suiteName: "uitesting-google-drive-\(UUID().uuidString)") ?? .standard
        var keychain = GoogleDriveStore.makeKeychain()
        keychain.memory = MemoryKeychain()
        let tokens = GoogleTokens(accessToken: "uitesting", refreshToken: "uitesting", expiresAt: .distantFuture) // i18n-ignore: UI-test fixture
        if let data = try? JSONEncoder().encode(tokens) {
            try? keychain.set(String(decoding: data, as: UTF8.self), account: GoogleDriveStore.tokensAccount)
        }
        let store = GoogleDriveStore(config: GoogleDriveConfig(clientID: "000000000000-uitesting.apps.googleusercontent.com", // i18n-ignore: UI-test fixture
                                                               redirectScheme: nil),
                                     defaults: defaults, keychain: keychain, transport: OfflineGoogleTransport(),
                                     presenter: CancellingGooglePresenter())
        func file(_ id: String, _ name: String, _ type: String) -> DriveFile {
            DriveFile(id: id, name: name, mimeType: type, modifiedTime: "2026-11-03T10:15:42.123Z", size: 400_000)
        }
        let time = file("uitesting3", "The Time Machine.azw3", "application/octet-stream") // i18n-ignore: UI-test fixture
        store.seedForUITesting(items: [
            GoogleDriveItem(id: "uitesting1", name: "Pride and Prejudice.epub", file: nil, state: .imported), // i18n-ignore: UI-test fixture
            GoogleDriveItem(id: "uitesting2", name: "Alice’s Adventures in Wonderland.epub", file: nil, state: .alreadyInLibrary), // i18n-ignore: UI-test fixture
            GoogleDriveItem(id: time.id, name: time.name, file: time, state: .updateAvailable(documentHash: sampleBook.documentHash)),
            GoogleDriveItem(id: "uitesting4", name: "Manual.pdf", file: nil, state: .unsupported), // i18n-ignore: UI-test fixture
        ], records: [(file("uitesting2", "Alice’s Adventures in Wonderland.epub", "application/epub+zip"), sampleBook.documentHash)]) // i18n-ignore: UI-test fixture
        return store
    }

    /// A tiny public-domain text (Lewis Carroll, 1865), built in code: no EPUB file ships in the app.
    static let sampleBook: ProcessedBook = {
        let text = "Alice was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do." // i18n-ignore: UI-test fixture (Debug only)
        let blocks = [
            Block(text: "Down the Rabbit-Hole", style: .heading1, xpointer: "/body/DocFragment[1]/body/h1", globalOffset: 0),
            Block(text: text, xpointer: "/body/DocFragment[1]/body/p", globalOffset: 20),
        ]
        return ProcessedBook(metadata: BookMetadata(title: "Alice’s Adventures in Wonderland", authors: ["Lewis Carroll"]),
                             documentHash: "00000000000000000000000000a11ce0",
                             metaHash: "00000000000000000000000000a11ce1",
                             chapters: [Chapter(spineIndex: 0, title: "Down the Rabbit-Hole", blocks: blocks)],
                             totalCharacters: 20 + text.count)
    }()
    static var settingsShowsOnlyBookDetails: Bool {
        isActive && ProcessInfo.processInfo.arguments.contains(settingsBookDetailsOnlyArgument)
    }

    /// The highlights mirrored from the watch: a throw-away store in UI-testing launches (seeded with
    /// `-UITestingSeedHighlights`), the standard defaults otherwise.
    @MainActor
    static func makeHighlights() -> HighlightsModel {
        guard isActive, let defaults = UserDefaults(suiteName: "uitesting-highlights-\(UUID().uuidString)") else {
            return HighlightsModel()
        }
        let store = HighlightStore(defaults: defaults)
        if ProcessInfo.processInfo.arguments.contains(seedHighlightsArgument) {
            let book = sampleBook
            let now = Date()
            let whole = BookPosition(chapterIndex: 0, blockIndex: 1, characterOffset: book.chapters[0].blocks[1].text.count)
            if let long = Highlight.make(from: BookPosition(chapterIndex: 0, blockIndex: 0), to: whole, in: book,
                                         chapterTitle: book.chapters[0].title, createdAt: now.addingTimeInterval(-60)) {
                store.add(long, documentHash: book.documentHash)
            }
            if let short = Highlight.make(from: BookPosition(chapterIndex: 0, blockIndex: 1),
                                          to: BookPosition(chapterIndex: 0, blockIndex: 1, characterOffset: 19), in: book,
                                          chapterTitle: book.chapters[0].title, createdAt: now) {
                store.add(short, documentHash: book.documentHash)
            }
        }
        return HighlightsModel(store: store)
    }
    #else
    /// Release builds have no UI-testing launches.
    static var isActive: Bool { false }
    static let libraryViewDefaults: UserDefaults? = nil
    static var settingsShowsOnlyBookDetails: Bool { false }
    @MainActor
    static func makeLibrary() -> LibraryStore { LibraryStore() }

    @MainActor
    static func makeHighlights() -> HighlightsModel { HighlightsModel() }
    @MainActor
    static func makeSyncSettings() -> SyncSettings { SyncSettings() }
    @MainActor
    static func makeReadestLibrary() -> ReadestLibraryModel { ReadestLibraryModel() }
    @MainActor
    static func makeDictionaryManager() -> DictionaryManager { DictionaryManager() }
    @MainActor
    static func makeOnlineMetadata() -> OnlineMetadataModel { OnlineMetadataModel() }
    @MainActor
    static func makeCatalogStore() -> CatalogStore { CatalogStore() }
    @MainActor
    static func makeGoogleDriveStore() -> GoogleDriveStore { GoogleDriveStore() }
    #endif
}

#if DEBUG
/// Fixed OPDS answers for UI tests (`-UITestingMockCatalogs`): Project Gutenberg's root is a navigation feed,
/// Standard Ebooks' new releases a page of three books (one offered only as PDF) with a next page, the added
/// "Home Library" and "Family Server" small navigation feeds that answer 401 unless the request carries
/// `credentials` (HTTP Basic). "Home Library" offers search through an OpenSearch description: "mars" finds two
/// books and a next page with a third, anything else nothing. Covers are generated images. Anything else fails
/// as if offline.
struct FixtureOPDSTransport: OPDSTransport {
    static let homeCatalog = OPDSCatalog(id: "uitesting.home", title: "Home Library", // i18n-ignore: UI-test fixture
                                         url: URL(string: "https://catalog.example.com/opds")!)
    static let familyCatalog = OPDSCatalog(id: "uitesting.family", title: "Family Server", // i18n-ignore: UI-test fixture
                                           url: URL(string: "https://family.example.com/opds")!)
    /// The sign-in both fixture servers accept (UI tests only, Debug builds only).
    static let credentials = OPDSCredentials(username: "reader", password: "fixture-password") // i18n-ignore: UI-test fixture

    private static let atom = "xmlns=\"http://www.w3.org/2005/Atom\" xmlns:dcterms=\"http://purl.org/dc/terms/\""

    private static let feeds: [String: String] = [
        OPDSCatalog.projectGutenberg.url.absoluteString: """
            <feed \(atom)><title>Project Gutenberg</title>
            <entry><id>popular</id><title>Popular</title><content type="text">Our most popular books.</content>
            <link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="https://www.gutenberg.org/ebooks/search.opds/?sort_order=downloads"/></entry>
            <entry><id>latest</id><title>Latest</title><content type="text">Our latest releases.</content>
            <link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="https://www.gutenberg.org/ebooks/search.opds/?sort_order=release_date"/></entry>
            </feed>
            """,
        OPDSCatalog.standardEbooks.url.absoluteString: """
            <feed \(atom)><title>Standard Ebooks - Newest Ebooks</title>
            <link rel="next" type="application/atom+xml" href="https://standardebooks.org/feeds/atom/new-releases?page=2"/>
            <entry><id>urn:uitesting:mars</id><title>A Fighting Man of Mars</title>
            <author><name>Edgar Rice Burroughs</name></author>
            <summary type="text">A courageous warrior of Barsoom seeks to rescue the woman he loves from savage creatures and malevolent tyrants.</summary>
            <dcterms:publisher>Standard Ebooks</dcterms:publisher><dcterms:issued>1931</dcterms:issued><dcterms:language>en</dcterms:language>
            <link rel="http://opds-spec.org/image" type="image/png" href="https://covers.example.com/mars.png"/>
            <link rel="enclosure" type="application/epub+zip" length="776651" href="https://standardebooks.org/uitesting/mars.epub"/></entry>
            <entry><id>urn:uitesting:zeno</id><title>Confessions of Zeno</title>
            <author><name>Italo Svevo</name></author>
            <summary type="text">To quit smoking, a man writes his memoirs.</summary>
            <link rel="http://opds-spec.org/image/thumbnail" type="image/png" href="https://covers.example.com/zeno.png"/>
            <link rel="enclosure" type="application/epub+zip" href="https://standardebooks.org/uitesting/zeno.epub"/></entry>
            <entry><id>urn:uitesting:atlas</id><title>A Scanned Atlas</title>
            <author><name>Unknown</name></author>
            <link rel="http://opds-spec.org/acquisition" type="application/pdf" href="https://standardebooks.org/uitesting/atlas.pdf"/></entry>
            </feed>
            """,
        homeCatalog.url.absoluteString: """
            <feed \(atom)><title>Home Library</title>
            <link rel="search" type="application/opensearchdescription+xml" href="https://catalog.example.com/opds/osd"/>
            <entry><id>new</id><title>Recently Added</title><content type="text">The latest books.</content>
            <link type="application/atom+xml;profile=opds-catalog" href="https://catalog.example.com/opds/new"/></entry>
            </feed>
            """,
        "https://catalog.example.com/opds/osd": """
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/"><ShortName>Home Library</ShortName>
            <Url type="text/html" template="https://catalog.example.com/search?q={searchTerms}"/>
            <Url type="application/atom+xml;profile=opds-catalog;kind=acquisition" template="/opds/search?q={searchTerms}"/>
            </OpenSearchDescription>
            """,
        "https://catalog.example.com/opds/search?q=mars": """
            <feed \(atom)><title>Home Library</title>
            <link rel="next" type="application/atom+xml;profile=opds-catalog" href="https://catalog.example.com/opds/search?q=mars&amp;page=2"/>
            <entry><id>urn:uitesting:princess</id><title>A Princess of Mars</title>
            <author><name>Edgar Rice Burroughs</name></author>
            <summary type="text">John Carter wakes on Barsoom.</summary>
            <link rel="http://opds-spec.org/image/thumbnail" type="image/png" href="https://covers.example.com/mars-princess.png"/>
            <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="https://catalog.example.com/opds/download/1/epub"/></entry>
            <entry><id>urn:uitesting:gods</id><title>The Gods of Mars</title>
            <author><name>Edgar Rice Burroughs</name></author>
            <link rel="http://opds-spec.org/image/thumbnail" type="image/png" href="https://covers.example.com/mars-gods.png"/>
            <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="https://catalog.example.com/opds/download/2/epub"/></entry>
            </feed>
            """,
        "https://catalog.example.com/opds/search?q=mars&page=2": """
            <feed \(atom)><title>Home Library</title>
            <entry><id>urn:uitesting:warlord</id><title>The Warlord of Mars</title>
            <author><name>Edgar Rice Burroughs</name></author>
            <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="https://catalog.example.com/opds/download/3/epub"/></entry>
            </feed>
            """,
        familyCatalog.url.absoluteString: """
            <feed \(atom)><title>Family Server</title>
            <entry><id>shared</id><title>Shared Books</title><content type="text">Books the family shares.</content>
            <link type="application/atom+xml;profile=opds-catalog" href="https://family.example.com/opds/shared"/></entry>
            </feed>
            """,
    ]

    /// The servers that answer 401 without the fixture sign-in.
    private static let lockedHosts: Set<String> = ["catalog.example.com", "family.example.com"]

    func get(_ url: URL, headers: [String: String]) async throws -> (data: Data, status: Int, url: URL) {
        if url.host == "covers.example.com" {
            let color: UIColor = url.lastPathComponent.hasPrefix("mars") ? .systemOrange : .systemTeal
            guard let png = UITesting.generatedCover(color) else { throw OPDSError.offline }
            return (png, 200, url)
        }
        if let host = url.host, Self.lockedHosts.contains(host),
           headers["Authorization"] != Self.credentials.authorizationHeader {
            return (Data(), 401, url)
        }
        if url.host == "catalog.example.com", url.path == "/opds/search", Self.feeds[url.absoluteString] == nil {
            // A search that finds nothing.
            return (Data("<feed \(Self.atom)><title>Home Library</title></feed>".utf8), 200, url)
        }
        guard let feed = Self.feeds[url.absoluteString] else { throw OPDSError.offline }
        return (Data(feed.utf8), 200, url)
    }
}
#endif

#if DEBUG
/// A fixed Readest library for UI tests and screenshots: the seeded sample book (so it shows as "in Readest")
/// and three public-domain books only in Readest, with generated covers. Downloads stop at 45 % so the
/// downloading state can be captured; uploads and deletions succeed.
struct MockReadestLibraryService: ReadestLibraryService {
    static let books: [ReadestCloudBook] = {
        let now = Date()
        func book(_ hash: String, _ title: String, _ author: String, _ age: TimeInterval) -> ReadestCloudBook {
            ReadestCloudBook(hash: hash, title: title, author: author, updatedAt: now.addingTimeInterval(-age),
                             uploadedAt: now.addingTimeInterval(-age))
        }
        return [
            book(UITesting.sampleBook.documentHash, "Alice’s Adventures in Wonderland", "Lewis Carroll", 10), // i18n-ignore: UI-test fixture
            book("00000000000000000000000000b00c01", "Pride and Prejudice", "Jane Austen", 20), // i18n-ignore: UI-test fixture
            book("00000000000000000000000000b00c02", "The Time Machine", "H. G. Wells", 30), // i18n-ignore: UI-test fixture
            book("00000000000000000000000000b00c03", "Frankenstein", "Mary Shelley", 40), // i18n-ignore: UI-test fixture
        ]
    }()

    func fetchBooks() async throws -> [ReadestCloudBook] { Self.books }

    func downloadBook(hash: String, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        for step in 1...9 {
            try await Task.sleep(nanoseconds: 150_000_000)
            progress(Double(step) * 0.05)
        }
        try await Task.sleep(nanoseconds: 600_000_000_000)
        throw CancellationError()
    }

    func cover(hash: String) async throws -> Data? {
        let colors: [UIColor] = [.systemIndigo, .systemTeal, .systemOrange, .systemPink]
        let color = colors[(Int(hash.suffix(1), radix: 16) ?? 0) % colors.count]
        let image = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 120)).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 120))
            UIColor.white.withAlphaComponent(0.85).setFill()
            ctx.fill(CGRect(x: 12, y: 30, width: 56, height: 6))
            ctx.fill(CGRect(x: 12, y: 44, width: 40, height: 6))
        }
        return image.pngData()
    }

    func upload(epubAt url: URL, book: ReadestUploadBook, existing: ReadestCloudBook?) async throws -> ReadestCloudBook {
        ReadestCloudBook(hash: book.hash, title: book.title, author: book.author, updatedAt: Date(), uploadedAt: Date())
    }

    func delete(_ book: ReadestCloudBook) async throws {}

    func storageUsage() async throws -> ReadestStorageUsage {
        ReadestStorageUsage(usage: 126_000_000, quota: 524_288_000)
    }

    func setReadingStatus(_ newMark: ReadStatusMark, for book: ReadestCloudBook) async throws -> ReadestCloudBook {
        book.withReadStatus(newMark)
    }
}

/// Fixed Open Library answers for UI tests and screenshots: public-domain books, generated covers, no network.
struct MockOnlineMetadataProvider: OnlineMetadataProviding {
    enum Mode: Sendable { case one, several, empty, offline }
    let mode: Mode

    static let alice = OnlineBookMatch(
        key: "/works/OL138052W", title: "Alice’s Adventures in Wonderland", authors: ["Lewis Carroll"], // i18n-ignore: UI-test fixture
        year: 1865, publisher: "Macmillan", subjects: ["Fantasy fiction", "Children’s stories"], // i18n-ignore: UI-test fixture
        description: "Alice follows a White Rabbit down a rabbit hole into a world of nonsense, where she meets the Cheshire Cat, the Mad Hatter and the Queen of Hearts, and grows and shrinks by turns.", // i18n-ignore: UI-test fixture
        coverID: 1)

    var matches: [OnlineBookMatch] {
        switch mode {
        case .one: return [Self.alice]
        case .several:
            return [Self.alice,
                    OnlineBookMatch(key: "/works/OL2W", title: "Alice’s Adventures in Wonderland and Through the Looking-Glass", // i18n-ignore: UI-test fixture
                                    authors: ["Lewis Carroll"], year: 1871, coverID: 2), // i18n-ignore: UI-test fixture
                    OnlineBookMatch(key: "/works/OL3W", title: "The Annotated Alice", authors: ["Lewis Carroll", "Martin Gardner"], // i18n-ignore: UI-test fixture
                                    year: 1960)]
        case .empty, .offline: return []
        }
    }

    func lookup(_ query: OnlineLookupQuery) async throws -> [OnlineBookMatch] {
        try await Task.sleep(nanoseconds: 300_000_000)
        if mode == .offline { throw OnlineMetadataError.offline }
        return matches
    }

    func description(for match: OnlineBookMatch) async throws -> String? { match.description }

    func cover(for match: OnlineBookMatch) async throws -> Data? {
        guard let id = match.coverID else { return nil }
        return UITesting.generatedCover(id == 1 ? .systemPurple : .systemGreen)
    }
}
#endif

#if DEBUG
/// Google Drive in UI tests (`-UITestingGoogleDrive`): every request fails as if offline.
struct OfflineGoogleTransport: GoogleHTTPTransport {
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) { throw GoogleDriveError.offline }
}

/// Google Drive in UI tests: the browser window is never opened; choosing books behaves as if the user closed it.
@MainActor
final class CancellingGooglePresenter: GoogleAuthPresenting {
    func authenticate(url: URL, callbackScheme: String) async throws -> URL { throw GoogleDriveError.signInCancelled }
}
#endif
