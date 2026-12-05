import XCTest
import UIKit
import ReaderCore
@testable import Folito

final class LogicTests: XCTestCase {
    func testCredentialsDefaultsAndNormalises() {
        let c = SyncSettingsValidator.credentials(server: "", user: " bob ", password: "pw")
        XCTAssertEqual(c?.serverURL.absoluteString, "https://sync.koreader.rocks")
        XCTAssertEqual(c?.username, "bob")
        XCTAssertEqual(SyncSettingsValidator.credentials(server: "example.com/", user: "a", password: "b")?.serverURL.absoluteString,
                       "https://example.com")
    }

    func testCredentialsRejectMissingFields() {
        XCTAssertNil(SyncSettingsValidator.credentials(server: "", user: "", password: "x"))
        XCTAssertNil(SyncSettingsValidator.credentials(server: "", user: "a", password: ""))
        XCTAssertNil(SyncSettingsValidator.credentials(server: "ftp://x", user: "a", password: "b"))
    }

    func testBookDisplay() {
        XCTAssertEqual(BookDisplay.author(from: []), "Unknown author")
        XCTAssertEqual(BookDisplay.author(from: ["A", " B "]), "A, B")
        XCTAssertEqual(BookDisplay.title("  ", fallbackFileName: "x.epub"), "x")
    }

    func testSchema() {
        let e = LibraryEntry(documentHash: "h", title: "T", author: "A", fileName: "h.wrbook", size: 5,
                             importedAt: Date(), sentToWatch: false)
        let m = WatchSchema.bookMetadata(for: e, formatVersion: 1)
        XCTAssertEqual(m["documentHash"] as? String, "h")
        XCTAssertEqual(m["size"] as? Int, 5)
        XCTAssertEqual(WatchSchema.deleteBook(hash: "h")["type"] as? String, "delete_book")
    }

    /// #70: the settings context lists the EPUB and KEPUB books (older entries without a format are EPUB), the only
    /// ones whose bookmarks and highlights the watch syncs with Readest.
    func testSettingsContextListsTheEPUBBooks() {
        func entry(_ hash: String, _ format: BookFormat?) -> LibraryEntry {
            var e = LibraryEntry(documentHash: hash, title: "T", author: "A", fileName: "\(hash).wrbook", size: 5,
                                 importedAt: Date(), sentToWatch: true)
            e.format = format?.rawValue
            return e
        }
        let books = WatchSchema.epubBooks(in: [entry("old", nil), entry("e", .epub), entry("k", .kepub),
                                               entry("t", .txt), entry("m", .azw3)])
        XCTAssertEqual(books, ["old", "e", "k"])
        let context = WatchSchema.settingsContext(typography: nil, epubBooks: books)
        XCTAssertEqual(BookSyncWire.epubBooks(from: context), books)
        XCTAssertNil(WatchSchema.settingsContext(typography: nil)[BookSyncWire.epubBooksKey], "unknown: no key")
    }

    func testSchemaCarriesCoverAndReadsProgress() {
        let e = LibraryEntry(documentHash: "h", title: "T", author: "A", fileName: "h.wrbook", size: 5,
                             importedAt: Date(), sentToWatch: false)
        XCTAssertNil(WatchSchema.bookMetadata(for: e, formatVersion: 1)["cover"])
        let jpeg = Data([0xFF, 0xD8, 0xFF])
        XCTAssertEqual(WatchSchema.bookMetadata(for: e, formatVersion: 1, cover: jpeg)["cover"] as? Data, jpeg)
        let c = WatchSchema.bookCover(hash: "h", cover: jpeg)
        XCTAssertEqual(c["type"] as? String, "book_cover")
        XCTAssertEqual(c["documentHash"] as? String, "h")
        let progress = WatchSchema.libraryProgress(from: ["type": "library", "progress": ["a": 43, "b": 101, "c": -1]])
        XCTAssertEqual(progress, ["a": 0.43])
        XCTAssertNil(WatchSchema.libraryProgress(from: ["type": "settings"]))
    }

    @MainActor
    func testSeriesText() {
        XCTAssertEqual(BookDetailView.seriesText(BookSeries(name: "Dune", index: 2)), "Book 2 of Dune")
        XCTAssertEqual(BookDetailView.seriesText(BookSeries(name: "Tales", index: 2.5)).contains("2"), true)
        XCTAssertEqual(BookDetailView.seriesText(BookSeries(name: "Dune")), "Part of Dune")
    }

    @MainActor
    func testCoverThumbnailsAndPlaceholder() throws {
        let big = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1800)).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 1800))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 100, y: 200, width: 1000, height: 120))
        }
        let png = try XCTUnwrap(big.pngData())
        let watch = try XCTUnwrap(CoverStore.watchJPEG(from: png))
        XCTAssertLessThanOrEqual(watch.count, CoverStore.watchMaxBytes)
        let thumb = try XCTUnwrap(CoverStore.thumbnail(png, maxPixels: CoverStore.libraryPixels))
        XCTAssertEqual(max(thumb.width, thumb.height), CoverStore.libraryPixels)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cover = EPUBCover(data: png, mediaType: "image/png", path: "c.png", source: .coverImageProperty)
        XCTAssertTrue(CoverStore.storeCover(cover, hash: "h", in: dir))
        XCTAssertNotNil(CoverImages.shared.cover(hash: "h", in: dir))
        let svg = EPUBCover(data: Data("<svg/>".utf8), mediaType: "image/svg+xml", path: "c.svg", source: .coverImageProperty)
        XCTAssertFalse(CoverStore.storeCover(svg, hash: "h", in: dir), "SVG covers get the placeholder")
        CoverImages.shared.invalidate(hash: "h")
        XCTAssertNil(CoverImages.shared.cover(hash: "h", in: dir))
        let placeholder = CoverImages.shared.placeholder(title: "Emma", author: "Jane Austen", size: CGSize(width: 40, height: 60))
        XCTAssertEqual(placeholder.size, CGSize(width: 40, height: 60))
    }

    func testInsecureWarning() {
        XCTAssertNil(SyncSettingsValidator.insecureWarning(server: "https://sync.example.org"))
        XCTAssertNil(SyncSettingsValidator.insecureWarning(server: "sync.example.org"))
        XCTAssertTrue(SyncSettingsValidator.insecureWarning(server: "http://192.168.1.5:8081")?.contains("home network") == true)
        XCTAssertTrue(SyncSettingsValidator.insecureWarning(server: "http://nas.local")?.contains("home network") == true)
        XCTAssertTrue(SyncSettingsValidator.insecureWarning(server: "http://nas")?.contains("home network") == true)
        XCTAssertTrue(SyncSettingsValidator.insecureWarning(server: "http://sync.example.org")?.contains("blocks") == true)
    }

    func testATSErrorMessage() {
        let msg = SyncSettingsValidator.message(for: URLError(.appTransportSecurityRequiresSecureConnection))
        XCTAssertTrue(msg.contains("https"))
    }

    func testSettingsSchemaAndLibraryContext() {
        let info = WatchSchema.clearedInfo(stamp: 7)
        XCTAssertEqual(info["type"] as? String, "settings")
        XCTAssertEqual(info["settingsStamp"] as? Int, 7)
        XCTAssertEqual(WatchSchema.librarySettingsStamp(from: ["type": "library", "hashes": [String](), "settingsStamp": 7]), 7)
        XCTAssertEqual(WatchSchema.librarySettingsStamp(from: ["type": "library", "hashes": [String]()]), 0)
        XCTAssertNil(WatchSchema.librarySettingsStamp(from: ["type": "settings", "settingsStamp": 7]))
        XCTAssertEqual(WatchSchema.libraryHashes(from: ["type": "library", "hashes": ["a", "b"]]), ["a", "b"])
        XCTAssertNil(WatchSchema.libraryHashes(from: ["type": "settings"]))
        XCTAssertEqual(WatchSchema.libraryTimeRemaining(from: ["type": "library", "hashes": ["a"]]), [:])
        XCTAssertEqual(WatchSchema.libraryTimeRemaining(from: ["type": "library",
                                                               "timeRemaining": ["a": 600.0, "b": -1.0, "c": 60]]),
                       ["a": 600, "c": 60])
        XCTAssertNil(WatchSchema.libraryTimeRemaining(from: ["type": "settings", "timeRemaining": ["a": 600.0]]))
    }

    @MainActor
    func testReconcileMarksUnsentWhenWatchLacksBook() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = LibraryStore(rootDirectory: dir)
        XCTAssertTrue(store.unsentBooks.isEmpty)
        store.reconcile(watchHashes: [], inFlight: [])
        XCTAssertTrue(store.entries.isEmpty)
    }

    /// A store with books "a" and "b", both confirmed on the watch.
    @MainActor
    private func storeWithBooksOnWatch() throws -> (LibraryStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let books = dir.appendingPathComponent("Books", isDirectory: true)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        let entries = ["a", "b"].map {
            LibraryEntry(documentHash: $0, title: $0, author: "A", fileName: LibraryEntry.fileName(forHash: $0),
                         size: 1, importedAt: Date(), sentToWatch: true)
        }
        for e in entries { try Data([1]).write(to: books.appendingPathComponent(e.fileName)) }
        try JSONEncoder().encode(entries).write(to: dir.appendingPathComponent("library.json"))
        return (LibraryStore(rootDirectory: dir), dir)
    }

    @MainActor
    func testBookRemovedOnWatchIsNotResent() throws {
        let (store, dir) = try storeWithBooksOnWatch()
        defer { try? FileManager.default.removeItem(at: dir) }
        // The message may arrive before or after the report: either way "a" is not sent back.
        store.markRemovedOnWatch(hash: "a", watchID: "W1")
        store.reconcile(watchHashes: ["b"], removed: ["a"], watchID: "W1", inFlight: [])
        XCTAssertTrue(store.unsentBooks.isEmpty)
        XCTAssertEqual(store.entries.first { $0.documentHash == "a" }?.removedOnWatch, "W1")
        XCTAssertEqual(BookWatchState(store.entries.first { $0.documentHash == "a" }!, inFlight: false), .removedOnWatch)
        // A later report that no longer lists it as removed still does not resend it (same watch).
        store.reconcile(watchHashes: ["b"], watchID: "W1", inFlight: [])
        XCTAssertTrue(store.unsentBooks.isEmpty)
        // The flag survives a relaunch.
        XCTAssertEqual(LibraryStore(rootDirectory: dir).entries.first { $0.documentHash == "a" }?.removedOnWatch, "W1")
        // A book that is merely missing (lost transfer, reinstalled watch app) is sent again.
        store.reconcile(watchHashes: [], watchID: "W1", inFlight: [])
        XCTAssertEqual(store.unsentBooks.map(\.entry.documentHash), ["b"])
    }

    @MainActor
    func testReadStatusIsPersistedMergedFromTheWatchAndSentBack() throws {
        let (store, dir) = try storeWithBooksOnWatch()
        defer { try? FileManager.default.removeItem(at: dir) }
        var notified = 0
        store.onReadStatusChanged = { notified += 1 }
        XCTAssertTrue(store.readStatusMarks.isEmpty, "libraries saved before read status decode without it")
        XCTAssertTrue(store.setReadStatus(ReadStatusMark(status: .finished, stamp: 10), hash: "a"))
        XCTAssertFalse(store.setReadStatus(ReadStatusMark(status: .finished, stamp: 10), hash: "a"), "same mark")
        XCTAssertFalse(store.setReadStatus(ReadStatusMark(status: .finished, stamp: 11), hash: "missing"))
        XCTAssertEqual(notified, 1)
        // The watch's marks: an older one for "a" is ignored, a newer one for "b" taken, unknown books dropped.
        let changed = store.mergeReadStatus(["a": ReadStatusMark(status: .unread, stamp: 9),
                                             "b": ReadStatusMark(status: .finished, stamp: 3),
                                             "zzz": ReadStatusMark(status: .finished, stamp: 99)])
        XCTAssertEqual(changed, ["b"])
        XCTAssertEqual(notified, 2)
        XCTAssertTrue(store.mergeReadStatus(["b": ReadStatusMark(status: .finished, stamp: 3)]).isEmpty, "resend")
        XCTAssertEqual(store.entries.filter(\.isFinished).map(\.documentHash).sorted(), ["a", "b"])
        // Survives a relaunch, and travels in the settings context the watch reads.
        let reloaded = LibraryStore(rootDirectory: dir)
        XCTAssertEqual(reloaded.readStatusMarks["a"], ReadStatusMark(status: .finished, stamp: 10))
        let context = WatchSchema.settingsContext(typography: nil, readStatus: reloaded.readStatusMarks)
        XCTAssertEqual(ReadStatusSync.decode(from: context), reloaded.readStatusMarks)
        XCTAssertNil(WatchSchema.settingsContext(typography: nil)[ReadStatusSync.key], "no key without marks")
        // The watch's report.
        var report: [String: Any] = ["type": "library", "hashes": ["a"]]
        XCTAssertNil(WatchSchema.libraryReadStatus(from: report), "older watch apps send none")
        report.merge(ReadStatusSync.context(for: ["a": ReadStatusMark(status: .unread, stamp: 20)])) { _, new in new }
        XCTAssertEqual(WatchSchema.libraryReadStatus(from: report)?["a"]?.status, .unread)
        XCTAssertNil(WatchSchema.libraryReadStatus(from: ["type": "settings", ReadStatusSync.key: "{}"]))
    }

    /// #167: the book details show "Sync Progress for This Book" only where it can do something. A book known to be
    /// outside the Readest library gets no Sync section (the actions explain it under Upload to Readest); an unknown
    /// link keeps the section, and so does any book with a service that keeps no library.
    func testBookDetailSyncSectionHiddenOnlyForBooksOutsideTheReadestLibrary() {
        let readest = ReadestConnectorFactory.id
        let kosync = KOSyncConnectorFactory.id
        func shows(_ connector: String?, _ linked: Set<String>?) -> Bool {
            BookDetailSyncRules.showsSyncSection(hash: "h", activeConnectorID: connector, readestLinked: linked)
        }
        func outside(_ connector: String?, _ linked: Set<String>?) -> Bool {
            BookDetailSyncRules.isOutsideLibrary(hash: "h", activeConnectorID: connector, readestLinked: linked)
        }
        XCTAssertFalse(shows(nil, nil), "sync off: no section")
        XCTAssertFalse(shows(nil, ["h"]))
        XCTAssertTrue(shows(readest, ["h", "x"]), "linked: the switch is shown")
        XCTAssertFalse(shows(readest, ["x"]), "outside the library: no useless switch")
        XCTAssertFalse(shows(readest, []))
        XCTAssertTrue(outside(readest, ["x"]), "the actions show the footnote instead")
        XCTAssertTrue(shows(readest, nil), "unknown link keeps today's behaviour")
        XCTAssertFalse(outside(readest, nil))
        XCTAssertTrue(shows(kosync, ["x"]), "KOReader Sync keeps no library: every book has the switch")
        XCTAssertFalse(outside(kosync, ["x"]))
        XCTAssertFalse(outside(nil, ["x"]), "sync off: no footnote")
    }

    /// #167: the per-book sync switch is persisted, merged with the watch's copy (newer wins) and sent in the
    /// settings context with the Readest links; without links the key is absent (the watch syncs every book).
    @MainActor
    func testBookSyncSwitchIsPersistedMergedAndSent() throws {
        let (store, dir) = try storeWithBooksOnWatch()
        defer { try? FileManager.default.removeItem(at: dir) }
        var notified = 0
        store.onBookSyncChanged = { notified += 1 }
        XCTAssertTrue(store.bookSyncSwitches.isEmpty, "libraries saved before the switch decode without it")
        XCTAssertTrue(store.entries.allSatisfy(\.syncsProgress), "on by default")
        store.setSyncEnabled(false, hash: "a", now: Date(timeIntervalSince1970: 100))
        store.setSyncEnabled(false, hash: "a")
        XCTAssertEqual(notified, 1, "unchanged switch: nothing to send")
        XCTAssertEqual(store.entries.first { $0.documentHash == "a" }?.syncsProgress, false)
        // The watch's copy: older for "a" ignored, newer for "b" taken, unknown books dropped.
        let changed = store.mergeBookSyncSwitches(["a": BookSyncSwitch(isOn: true, stamp: 5),
                                                   "b": BookSyncSwitch(isOn: false, stamp: 7),
                                                   "zzz": BookSyncSwitch(isOn: false, stamp: 9)])
        XCTAssertEqual(changed, ["b"])
        XCTAssertEqual(notified, 2)
        let reloaded = LibraryStore(rootDirectory: dir)
        XCTAssertEqual(reloaded.bookSyncSwitches.keys.sorted(), ["a", "b"])
        let context = WatchSchema.settingsContext(typography: nil, bookSync: reloaded.bookSyncSwitches,
                                                  readestLinked: ["b"])
        XCTAssertEqual(BookSyncWire.switches(from: context), reloaded.bookSyncSwitches)
        XCTAssertEqual(BookSyncWire.readestLinked(from: context), ["b"])
        let plain = WatchSchema.settingsContext(typography: nil)
        XCTAssertNil(plain[BookSyncWire.switchesKey])
        XCTAssertNil(plain[BookSyncWire.readestLinkedKey], "links unknown: no key, every book syncs")
        // The watch's report.
        var report: [String: Any] = ["type": "library", "hashes": ["a"]]
        XCTAssertNil(WatchSchema.libraryBookSync(from: report), "older watch apps send none")
        report.merge(BookSyncWire.context(switches: ["a": BookSyncSwitch(isOn: true, stamp: 20)])) { _, new in new }
        XCTAssertEqual(WatchSchema.libraryBookSync(from: report)?["a"]?.isOn, true)
    }

    @MainActor
    func testExplicitSendClearsRemovedOnWatch() throws {
        let (store, dir) = try storeWithBooksOnWatch()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.markRemovedOnWatch(hash: "a", watchID: "W1")
        store.clearRemovedOnWatch(hash: "a")
        XCTAssertEqual(store.unsentBooks.map(\.entry.documentHash), ["a"])
        store.markRemovedOnWatch(hash: "a", watchID: "W1")
        store.markSent(hash: "a")
        XCTAssertNil(store.entries.first { $0.documentHash == "a" }?.removedOnWatch)
    }

    @MainActor
    func testNewWatchInstallationGetsRemovedBooksAgain() throws {
        let (store, dir) = try storeWithBooksOnWatch()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.markRemovedOnWatch(hash: "a", watchID: "W1")
        // A reset / re-paired watch reports an empty library: no deletion, so everything goes to it.
        store.reconcile(watchHashes: [], watchID: "W2", inFlight: [])
        XCTAssertEqual(Set(store.unsentBooks.map(\.entry.documentHash)), ["a", "b"])
        XCTAssertTrue(store.entries.allSatisfy { !$0.isRemovedOnWatch })
    }

    func testBookRemovedSchema() {
        XCTAssertEqual(WatchSchema.bookRemoved(from: ["type": "book_removed", "documentHash": "h", "watchID": "W"])?.hash, "h")
        XCTAssertEqual(WatchSchema.bookRemoved(from: ["type": "book_removed", "documentHash": "h", "watchID": "W"])?.watchID, "W")
        XCTAssertNil(WatchSchema.bookRemoved(from: ["type": "book_removed", "documentHash": "h"])?.watchID)
        XCTAssertNil(WatchSchema.bookRemoved(from: ["type": "delete_book", "documentHash": "h"]))
        XCTAssertEqual(WatchSchema.libraryReport(from: ["type": "library", "hashes": ["a"], "removed": ["b"], "watchID": "W"]),
                       WatchSchema.LibraryReport(hashes: ["a"], removed: ["b"], watchID: "W"))
        // Watch apps that predate the keys.
        XCTAssertEqual(WatchSchema.libraryReport(from: ["type": "library", "hashes": ["a"]]),
                       WatchSchema.LibraryReport(hashes: ["a"]))
        XCTAssertNotEqual(BookWatchState.removedOnWatch.text, BookWatchState.waiting.text)
        XCTAssertNotEqual(BookWatchState.removedOnWatch.sendActionTitle, BookWatchState.onWatch.sendActionTitle)
    }

    func testClearedSettingsSchema() {
        let info = WatchSchema.clearedInfo(stamp: 42)
        XCTAssertEqual(info["type"] as? String, "settings")
        XCTAssertEqual(info["sync_cleared"] as? Bool, true)
        XCTAssertEqual(info["settingsStamp"] as? Int, 42)
        XCTAssertEqual(info["settingsVersion"] as? Int, 1)
        XCTAssertNil(info["sync_connector"])
        XCTAssertNil(info["sync_credentials"])
        let cleared = WatchSchema.settingsContext(clearedStamp: 9, typography: nil)
        XCTAssertEqual(cleared["sync_cleared"] as? Bool, true)
        XCTAssertEqual(cleared["settingsStamp"] as? Int, 9)
        // Never turned off: the context says nothing about sync.
        for context in [WatchSchema.settingsContext(clearedStamp: nil, typography: nil),
                        WatchSchema.settingsContext(clearedStamp: 0, typography: nil)] {
            XCTAssertEqual(context["type"] as? String, "settings")
            XCTAssertEqual(context["settingsVersion"] as? Int, 1)
            XCTAssertNil(context["sync_cleared"])
            XCTAssertNil(context["settingsStamp"])
        }
    }

    func testCredentialsMessageSchema() {
        let readest = SyncCredentials([ReadestConnectorFactory.Key.email: "a@b.c",
                                       ReadestConnectorFactory.Key.session: "{}"])
        let info = WatchSchema.credentialsMessage(connectorID: "readest", credentials: readest, stamp: 3)
        XCTAssertEqual(info["type"] as? String, "credentials")
        XCTAssertEqual(info["sync_connector"] as? String, "readest")
        XCTAssertEqual(info["settingsVersion"] as? Int, 1)
        XCTAssertEqual(info["settingsStamp"] as? Int, 3)
        XCTAssertEqual(SyncSettingsWire.decode(info)?.1, readest)
        XCTAssertEqual(WatchSchema.credentialsStamp(from: info), 3)
        XCTAssertNil(WatchSchema.credentialsStamp(from: WatchSchema.clearedInfo(stamp: 3)))
        XCTAssertNil(WatchSchema.credentialsStamp(from: WatchSchema.deleteBook(hash: "a")))
    }

    func testCredentialsAreSentUntilTheWatchReportsTheirStamp() {
        XCTAssertTrue(WatchSchema.needsCredentials(watchStamp: nil, phoneStamp: 5), "watch has not reported yet")
        XCTAssertTrue(WatchSchema.needsCredentials(watchStamp: 0, phoneStamp: 5), "new or reinstalled watch app")
        XCTAssertTrue(WatchSchema.needsCredentials(watchStamp: 4, phoneStamp: 5))
        XCTAssertFalse(WatchSchema.needsCredentials(watchStamp: 5, phoneStamp: 5))
        XCTAssertFalse(WatchSchema.needsCredentials(watchStamp: 6, phoneStamp: 5))
    }

    /// Issue #57: nothing the phone sends to the watch may contain the password the user typed.
    func testNothingSentToTheWatchContainsThePlaintextPassword() async throws {
        let password = "Plaintext-Pässword-1234"
        let factory = KOSyncConnectorFactory()
        typealias Key = KOSyncConnectorFactory.Key
        let stored = try await factory.signIn(fields: [Key.server: "https://sync.example.org", Key.user: "alice",
                                                       Key.password: password], session: .shared)
        XCTAssertEqual(stored[Key.password], password, "the iPhone Keychain copy keeps it for the form")
        let settings = SyncSettings.watchSettings(factory: factory, credentials: stored, stamp: 7)
        XCTAssertNil(settings.credentials[Key.password])
        XCTAssertEqual(settings.credentials[Key.authKey], KOSyncClient.authKey(forPassword: password))
        XCTAssertEqual(settings.credentials[Key.user], "alice")
        var typography = ReaderTypography.default
        typography.stamp = 3
        let payloads: [[String: Any]] = [
            WatchSchema.credentialsMessage(connectorID: settings.connectorID, credentials: settings.credentials,
                                           stamp: settings.stamp),
            WatchSchema.settingsContext(clearedStamp: nil, typography: typography),
            WatchSchema.settingsContext(clearedStamp: 9, typography: typography),
            WatchSchema.clearedInfo(stamp: 9),
        ]
        for payload in payloads {
            XCTAssertNil(payload[Key.password])
            for (key, value) in payload {
                XCTAssertFalse("\(key) \(value)".contains(password), "\(key) carries the plaintext password")
            }
            // What WatchConnectivity actually writes: a property list.
            let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(password))
        }
        // The settings context (kept on disk by the system) carries no credentials of any connector.
        for context in payloads.dropFirst() {
            XCTAssertNil(context["sync_credentials"])
            XCTAssertNil(context["sync_connector"])
        }
    }
}

@MainActor
final class SyncOptionalTests: XCTestCase {
    private func make() -> (SyncSettings, KeychainStore, UserDefaults) {
        let kc = KeychainStore(service: "test.folito.\(UUID().uuidString)")
        let d = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        return (SyncSettings(keychain: kc, defaults: d, clientFactory: { _ in MockKOSyncClient() }), kc, d)
    }

    func testPrefilledDefaultServerDoesNotMeanConfigured() {
        let (s, _, _) = make()
        XCTAssertEqual(s.selectedConnectorID, "", "sync starts on None")
        s.selectedConnectorID = KOSyncConnectorFactory.id
        XCTAssertEqual(s.server, SyncSettingsValidator.defaultServer)
        XCTAssertFalse(s.isSyncOn)
        XCTAssertNil(s.savedForWatch())
        XCTAssertNil(s.clearedStamp)
        s.username = "u" // typing without saving does not turn sync on
        XCTAssertFalse(s.isSyncOn)
    }

    func testSaveTurnsOnAndTurnOffClearsEverything() async throws {
        let (s, kc, _) = make()
        s.selectedConnectorID = KOSyncConnectorFactory.id
        s.username = "u"; s.password = "p"
        await s.save()
        try XCTSkipUnless(s.isSyncOn, "Keychain unavailable in this test host")
        XCTAssertEqual(s.savedForWatch()?.connectorID, KOSyncConnectorFactory.id)
        XCTAssertEqual(s.savedForWatch()?.credentials[KOSyncConnectorFactory.Key.user], "u")
        XCTAssertNil(s.savedForWatch()?.credentials[KOSyncConnectorFactory.Key.password], "the watch never gets the password")
        XCTAssertEqual(s.savedForWatch()?.credentials[KOSyncConnectorFactory.Key.authKey], KOSyncClient.authKey(forPassword: "p"))
        XCTAssertNil(s.clearedStamp)
        var turnedOff = 0
        s.onTurnOff = { turnedOff += 1 }
        s.turnOff()
        XCTAssertEqual(turnedOff, 1)
        XCTAssertFalse(s.isSyncOn)
        XCTAssertNil(kc.get(account: KOSyncConnectorFactory.Key.user))
        XCTAssertNil(kc.get(account: KOSyncConnectorFactory.Key.password))
        XCTAssertNil(s.savedForWatch())
        XCTAssertEqual(s.selectedConnectorID, "")
        XCTAssertEqual(s.username, "")
        XCTAssertEqual(s.password, "")
        let cleared = s.clearedStamp
        XCTAssertNotNil(cleared)
        // Saving again supersedes the cleared state with a strictly newer stamp.
        s.selectedConnectorID = KOSyncConnectorFactory.id
        s.username = "u"; s.password = "p"
        await s.save()
        XCTAssertNil(s.clearedStamp)
        XCTAssertGreaterThan(s.savedForWatch()?.stamp ?? 0, cleared ?? Int.max)
        s.turnOff()
    }

    func testSwitchingServiceShowsItsOwnForm() {
        let (s, _, _) = make()
        s.selectedConnectorID = ReadestConnectorFactory.id
        XCTAssertEqual(Set(s.fields.keys), [ReadestConnectorFactory.Key.email, ReadestConnectorFactory.Key.password])
        XCTAssertFalse(s.selectedFactory?.descriptor.supportsConnectionTest ?? true,
                       "the phone never refreshes a Readest session (the watch owns it)")
        XCTAssertNil(s.insecureWarning)
        s.selectedConnectorID = ""
        XCTAssertTrue(s.fields.isEmpty)
    }

    func testReadestMissingFields() async {
        let (s, _, _) = make()
        s.selectedConnectorID = ReadestConnectorFactory.id
        await s.save()
        XCTAssertEqual(s.status, .missingFieldsStatus(for: ReadestConnectorFactory.id))
        XCTAssertFalse(s.isSyncOn)
    }

    func testTurnOffWithoutEverConfiguringStillProducesClearedState() {
        let (s, _, _) = make()
        s.turnOff()
        XCTAssertFalse(s.isSyncOn)
        XCTAssertNotNil(s.clearedStamp)
    }
}
