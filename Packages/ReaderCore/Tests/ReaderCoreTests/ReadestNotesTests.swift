import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ReaderCore

/// Bookmarks and highlights as Readest notes (#70): the note ids, the split at spine items, the merge with the
/// server's notes (timestamps, tombstones) and the `/api/sync` requests.
final class ReadestNotesTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let identity = BookIdentity(partialMD5: "5d41402abc4b2a76b9719d911017c592",
                                        metaHash: "7d793037a0760186574b0282f2f435e7")

    /// Two spine items (DocFragment[2] and [3]), one chapter each.
    private var book: ProcessedBook {
        let one = [("Chapter One", "h1"), ("Alice was beginning to get very tired.", "p"),
                   ("So she was considering in her own mind.", "p[2]")]
        let two = [("Chapter Two", "h1"), ("Curiouser and curiouser cried Alice.", "p"),
                   ("Now I am opening out like the largest telescope.", "p[2]")]
        var offset = 0
        func blocks(_ list: [(String, String)], spine: Int) -> [Block] {
            list.map { text, path in
                defer { offset += text.count }
                return Block(text: text, xpointer: "/body/DocFragment[\(spine)]/body/\(path)", globalOffset: offset)
            }
        }
        let c1 = Chapter(spineIndex: 2, title: "One", blocks: blocks(one, spine: 2))
        let c2 = Chapter(spineIndex: 3, title: "Two", blocks: blocks(two, spine: 3))
        return ProcessedBook(metadata: BookMetadata(title: "Alice", authors: []), documentHash: identity.partialMD5,
                             metaHash: identity.metaHash!, chapters: [c1, c2], totalCharacters: offset)
    }

    private func pos(_ chapter: Int, _ block: Int, _ offset: Int = 0) -> BookPosition {
        BookPosition(chapterIndex: chapter, blockIndex: block, characterOffset: offset)
    }

    private func highlight(_ a: BookPosition, _ b: BookPosition, at seconds: TimeInterval = 0, id: UUID = UUID()) throws -> Highlight {
        try XCTUnwrap(Highlight.make(from: a, to: b, in: book, chapterTitle: "One",
                                     createdAt: t0.addingTimeInterval(seconds), id: id))
    }

    private func reconcile(highlights: [Highlight] = [], bookmarks: [Bookmark] = [], ids: ReadestNoteIDs = ReadestNoteIDs(),
                           remote: [ReadestNote]) -> ReadestNotesSync.Result {
        ReadestNotesSync.reconcile(book: book, identity: identity, highlights: HighlightList(highlights),
                                   bookmarks: BookmarkList(bookmarks), ids: ids, remote: remote)
    }

    /// A highlight made in the Readest app: 7-character id, a CFI and the XPointers the app adds.
    private func readestHighlight(id: String = "k3x9a2b", xp0: String? = "/body/DocFragment[2]/body/p/text().6",
                                  xp1: String? = "/body/DocFragment[2]/body/p/text().15", cfi: String? = nil,
                                  updated: TimeInterval = 100, deleted: TimeInterval? = nil) -> ReadestNote {
        ReadestNote(id: id, type: "annotation", bookHash: identity.partialMD5, metaHash: identity.metaHash, cfi: cfi,
                    xpointer0: xp0, xpointer1: xp1, text: "was begin", style: "underline", color: "green",
                    note: "my note", createdAt: t0.addingTimeInterval(50), updatedAt: t0.addingTimeInterval(updated),
                    deletedAt: deleted.map { t0.addingTimeInterval($0) })
    }

    // MARK: Ids

    func testNoteIDs() throws {
        let id = try XCTUnwrap(UUID(uuidString: "1B4E28BA-2FA1-11D2-883F-0016D3CCA427"))
        XCTAssertEqual(ReadestNoteID.own(id), "folito-1b4e28ba-2fa1-11d2-883f-0016d3cca427")
        XCTAssertEqual(ReadestNoteID.own(id, piece: 2), "folito-1b4e28ba-2fa1-11d2-883f-0016d3cca427-2")
        XCTAssertEqual(ReadestNoteID.parse(ReadestNoteID.own(id))?.id, id)
        XCTAssertEqual(ReadestNoteID.parse(ReadestNoteID.own(id, piece: 2))?.piece, 2)
        XCTAssertNil(ReadestNoteID.parse("k3x9a2b"))
        XCTAssertNil(ReadestNoteID.parse("folito-not-a-uuid"))
        XCTAssertNil(ReadestNoteID.parse(ReadestNoteID.own(id) + "-x"))
        // A note made elsewhere always gets the same Folito id.
        XCTAssertEqual(ReadestNoteID.localID(forRemote: "k3x9a2b"), ReadestNoteID.localID(forRemote: "k3x9a2b"))
        XCTAssertNotEqual(ReadestNoteID.localID(forRemote: "k3x9a2b"), ReadestNoteID.localID(forRemote: "k3x9a2c"))

        var ids = ReadestNoteIDs()
        ids.add("k3x9a2b", for: id)
        ids.add("k3x9a2b", for: id)
        XCTAssertEqual(ids.noteIDs(for: id), ["k3x9a2b"])
        XCTAssertEqual(ids.localID(for: "k3x9a2b"), id)
        let decoded = try JSONDecoder().decode(ReadestNoteIDs.self, from: JSONEncoder().encode(ids))
        XCTAssertEqual(decoded, ids)
    }

    func testNoteIDStorePerBook() {
        let name = "ReadestNotesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ReadestNoteIDStore(defaults: defaults)
        var ids = ReadestNoteIDs()
        ids.add("abc", for: UUID())
        store.save(ids, documentHash: "a")
        store.save(ids, documentHash: "b")
        XCTAssertEqual(ReadestNoteIDStore(defaults: defaults).load(documentHash: "a"), ids)
        store.remove(documentHash: "a")
        XCTAssertTrue(store.load(documentHash: "a").isEmpty)
        store.save(ReadestNoteIDs(), documentHash: "b")
        XCTAssertNil(store.all()["b"])
    }

    // MARK: Split and CFI

    func testHighlightAcrossSpineItemsSplitsIntoOneRangePerItem() throws {
        let whole = HighlightRange(pos(0, 2, 7), pos(1, 1, 10))
        XCTAssertNil(HighlightCFI.cfi(for: whole, in: book), "a CFI range cannot leave its spine item")
        let pieces = whole.splitBySpineItem(in: book)
        XCTAssertEqual(pieces, [HighlightRange(pos(0, 2, 7), pos(0, 2, 39)), HighlightRange(pos(1, 0), pos(1, 1, 10))])
        XCTAssertEqual(pieces.map { HighlightCFI.cfi(for: $0, in: book) },
                       ["epubcfi(/6/4!/4/6,/1:7,/1:39)", "epubcfi(/6/6!/4,/2/1:0,/4/1:10)"])
        // Each piece's CFI places it again.
        for piece in pieces {
            XCTAssertEqual(HighlightCFI.range(fromCFI: try XCTUnwrap(HighlightCFI.cfi(for: piece, in: book)), in: book), piece)
        }
        // Within one spine item: one piece, the range itself.
        let inside = HighlightRange(pos(0, 1, 6), pos(0, 2, 3))
        XCTAssertEqual(inside.splitBySpineItem(in: book), [inside])
        // A piece without any character is dropped (the range ends at the very start of the next item).
        XCTAssertEqual(HighlightRange(pos(0, 2, 7), pos(1, 0, 0)).splitBySpineItem(in: book),
                       [HighlightRange(pos(0, 2, 7), pos(0, 2, 39))])
        XCTAssertEqual(HighlightRange(pos(5, 0), pos(5, 1)).splitBySpineItem(in: book), [], "not in the book")
    }

    // MARK: Upload

    func testNewHighlightAcrossChaptersGoesUpAsOneNotePerSpineItem() throws {
        let h = try highlight(pos(0, 2, 7), pos(1, 1, 10), at: 5)
        let result = reconcile(highlights: [h], remote: [])
        XCTAssertFalse(result.highlightsChanged)
        XCTAssertEqual(result.push.map(\.id), [ReadestNoteID.own(h.id), ReadestNoteID.own(h.id, piece: 1)])
        let first = result.push[0], second = result.push[1]
        XCTAssertEqual(first.type, "annotation")
        XCTAssertEqual(first.bookHash, identity.partialMD5)
        XCTAssertEqual(first.metaHash, identity.metaHash)
        XCTAssertEqual(first.xpointer0, "/body/DocFragment[2]/body/p[2]/text().7")
        XCTAssertEqual(first.xpointer1, "/body/DocFragment[2]/body/p[2]/text().39")
        XCTAssertEqual(first.text, "was considering in her own mind.")
        XCTAssertNil(first.cfi, "Readest makes the CFI from the XPointers with the real document")
        XCTAssertEqual(first.style, "highlight")
        XCTAssertEqual(first.color, "yellow")
        XCTAssertEqual(first.createdAt, h.createdAt)
        XCTAssertEqual(first.updatedAt, h.updatedAt)
        XCTAssertNil(first.deletedAt)
        XCTAssertEqual(second.xpointer0, "/body/DocFragment[3]/body/h1")
        XCTAssertEqual(second.xpointer1, "/body/DocFragment[3]/body/p/text().10")
        XCTAssertEqual(second.text, "Chapter Two\nCuriouser")
    }

    func testNewBookmarkGoesUp() throws {
        let b = try XCTUnwrap(Bookmark.make(at: pos(1, 2, 4), in: book, chapterTitle: "Two", createdAt: t0))
        let result = reconcile(bookmarks: [b], remote: [])
        let n = try XCTUnwrap(result.push.first)
        XCTAssertEqual(result.push.count, 1)
        XCTAssertEqual(n.id, ReadestNoteID.own(b.id))
        XCTAssertEqual(n.type, "bookmark")
        XCTAssertEqual(n.xpointer0, "/body/DocFragment[3]/body/p[2]/text().4")
        XCTAssertNil(n.xpointer1)
        XCTAssertEqual(n.text, b.snippet)
    }

    func testDeletedItemsThatNeverReachedReadestAreNotSent() throws {
        var h = try highlight(pos(0, 1, 0), pos(0, 1, 5))
        h.isDeleted = true
        var b = try XCTUnwrap(Bookmark.make(at: pos(0, 1), in: book, chapterTitle: nil, createdAt: t0))
        b.isDeleted = true
        XCTAssertEqual(reconcile(highlights: [h], bookmarks: [b], remote: []).push, [])
    }

    // MARK: Download

    func testHighlightMadeInReadestIsAddedOnceAndRemembered() throws {
        let note = readestHighlight()
        let result = reconcile(remote: [note])
        XCTAssertTrue(result.highlightsChanged)
        let h = try XCTUnwrap(result.highlights.items.first)
        XCTAssertEqual(h.id, ReadestNoteID.localID(forRemote: note.id))
        XCTAssertEqual(h.range, HighlightRange(pos(0, 1, 6), pos(0, 1, 15)))
        XCTAssertEqual(h.text, "was begin")
        XCTAssertEqual(h.chapterTitle, "One")
        XCTAssertEqual(h.createdAt, t0.addingTimeInterval(50))
        XCTAssertEqual(h.updatedAt, t0.addingTimeInterval(100))
        XCTAssertEqual(result.ids.noteIDs(for: h.id), [note.id])
        XCTAssertEqual(result.push, [], "nothing goes back")

        // The next sync changes nothing.
        let again = ReadestNotesSync.reconcile(book: book, identity: identity, highlights: result.highlights,
                                               bookmarks: result.bookmarks, ids: result.ids, remote: [note])
        XCTAssertFalse(again.highlightsChanged)
        XCTAssertEqual(again.push, [])
    }

    func testHighlightWithOnlyACFIIsPlacedByIt() throws {
        let note = readestHighlight(xp0: nil, xp1: nil, cfi: "epubcfi(/6/6!/4/4,/1:0,/1:9)")
        let h = try XCTUnwrap(reconcile(remote: [note]).highlights.items.first)
        XCTAssertEqual(h.range, HighlightRange(pos(1, 1, 0), pos(1, 1, 9)))
        XCTAssertEqual(h.text, "Curiouser")
        // A note Folito cannot place is left out (and not deleted on the server).
        let lost = readestHighlight(id: "zz", xp0: "/body/DocFragment[9]/body/p", xp1: "/body/DocFragment[9]/body/p")
        let result = reconcile(remote: [lost])
        XCTAssertTrue(result.highlights.isEmpty)
        XCTAssertEqual(result.push, [])
    }

    func testOtherNoteTypesAreIgnored() {
        var excerpt = readestHighlight(id: "e1")
        excerpt.type = "excerpt"
        var ink = readestHighlight(id: "i1")
        ink.type = "ink"
        let result = reconcile(remote: [excerpt, ink])
        XCTAssertTrue(result.highlights.isEmpty)
        XCTAssertTrue(result.bookmarks.isEmpty)
    }

    func testReadestNoteOnTheSamePassageIsPairedNotDuplicated() throws {
        let local = try highlight(pos(0, 1, 6), pos(0, 1, 15), at: 10)
        let note = readestHighlight(updated: 5)
        let result = reconcile(highlights: [local], remote: [note])
        XCTAssertEqual(result.highlights.items.map(\.id), [local.id])
        XCTAssertEqual(result.ids.localID(for: note.id), local.id)
        // Folito's copy is newer: it is pushed under the Readest id, keeping the note's other fields.
        let pushed = try XCTUnwrap(result.push.first)
        XCTAssertEqual(result.push.count, 1)
        XCTAssertEqual(pushed.id, note.id)
        XCTAssertEqual(pushed.note, "my note")
        XCTAssertEqual(pushed.color, "green")
    }

    func testReadestBookmarkIsAddedAndItsDeletionGoesBack() throws {
        let note = ReadestNote(id: "bm1", type: "bookmark", bookHash: identity.partialMD5,
                               cfi: "epubcfi(/6/6!/4/6,/1:0,/1:20)", text: "Now I am", note: "",
                               createdAt: t0, updatedAt: t0.addingTimeInterval(1))
        let result = reconcile(remote: [note])
        let b = try XCTUnwrap(result.bookmarks.items.first)
        XCTAssertEqual(b.position, pos(1, 2, 0))
        XCTAssertEqual(b.chapterTitle, "Two")
        XCTAssertEqual(b.id, ReadestNoteID.localID(forRemote: "bm1"))

        var bookmarks = result.bookmarks
        bookmarks.remove(id: b.id, at: t0.addingTimeInterval(60))
        let deleted = ReadestNotesSync.reconcile(book: book, identity: identity, highlights: result.highlights,
                                                 bookmarks: bookmarks, ids: result.ids, remote: [note])
        let tombstone = try XCTUnwrap(deleted.push.first)
        XCTAssertEqual(tombstone.id, "bm1")
        XCTAssertEqual(tombstone.deletedAt, t0.addingTimeInterval(60))
        XCTAssertEqual(tombstone.updatedAt, t0.addingTimeInterval(60))
        XCTAssertEqual(tombstone.cfi, note.cfi, "the server's other fields stay as they are")
    }

    // MARK: Merge

    func testNewerDeletionInReadestDeletesTheWholeSplitHighlight() throws {
        let h = try highlight(pos(0, 2, 7), pos(1, 1, 10), at: 0)
        let pushed = reconcile(highlights: [h], remote: []).push
        // Readest has both pieces; the second was deleted there later.
        var second = pushed[1]
        second.deletedAt = t0.addingTimeInterval(30)
        let result = reconcile(highlights: [h], remote: [pushed[0], second])
        let local = try XCTUnwrap(result.highlights.highlight(id: h.id))
        XCTAssertTrue(local.isDeleted)
        XCTAssertEqual(local.updatedAt, t0.addingTimeInterval(30))
        XCTAssertEqual(result.push, [], "Readest's state already stands")
    }

    func testNewerDeletionInFolitoTombstonesEveryLivePiece() throws {
        let h = try highlight(pos(0, 2, 7), pos(1, 1, 10), at: 0)
        let pushed = reconcile(highlights: [h], remote: []).push
        var list = HighlightList([h])
        list.remove(id: h.id, at: t0.addingTimeInterval(40))
        let result = ReadestNotesSync.reconcile(book: book, identity: identity, highlights: list,
                                                bookmarks: BookmarkList(), ids: ReadestNoteIDs(), remote: pushed)
        XCTAssertEqual(result.push.map(\.id), pushed.map(\.id))
        XCTAssertTrue(result.push.allSatisfy { $0.deletedAt == t0.addingTimeInterval(40) })
        XCTAssertFalse(result.highlightsChanged)
    }

    func testOlderRemoteCopyDoesNotWinAndATieGoesToTheDeletion() throws {
        let note = readestHighlight(updated: 100)
        let id = ReadestNoteID.localID(forRemote: note.id)
        var ids = ReadestNoteIDs()
        ids.add(note.id, for: id)
        var local = try highlight(pos(0, 1, 6), pos(0, 1, 15), at: 50, id: id)
        local.updatedAt = t0.addingTimeInterval(100)
        local.isDeleted = true
        // Same millisecond: the deletion (Folito's) wins and goes up.
        var result = reconcile(highlights: [local], ids: ids, remote: [note])
        XCTAssertEqual(result.push.first?.deletedAt, t0.addingTimeInterval(100))
        XCTAssertTrue(try XCTUnwrap(result.highlights.highlight(id: id)).isDeleted)
        // Same millisecond, the deletion on Readest's side: Folito takes it.
        local.isDeleted = false
        result = reconcile(highlights: [local], ids: ids, remote: [readestHighlight(updated: 90, deleted: 100)])
        XCTAssertTrue(try XCTUnwrap(result.highlights.highlight(id: id)).isDeleted)
        XCTAssertEqual(result.push, [])
        // Sub-millisecond differences are a tie (Readest keeps milliseconds): nothing to do.
        local.updatedAt = t0.addingTimeInterval(100.0002)
        result = reconcile(highlights: [local], ids: ids, remote: [note])
        XCTAssertFalse(result.highlightsChanged)
        XCTAssertEqual(result.push, [])
    }

    func testNewerRemoteCopyMovesTheHighlightAndKeepsItsCreationTime() throws {
        let note = readestHighlight(xp0: "/body/DocFragment[2]/body/p/text().0",
                                    xp1: "/body/DocFragment[2]/body/p/text().5", updated: 200)
        let id = ReadestNoteID.localID(forRemote: note.id)
        var ids = ReadestNoteIDs()
        ids.add(note.id, for: id)
        let local = try highlight(pos(0, 1, 6), pos(0, 1, 15), at: 10, id: id)
        let result = reconcile(highlights: [local], ids: ids, remote: [note])
        let h = try XCTUnwrap(result.highlights.highlight(id: id))
        XCTAssertEqual(h.text, "Alice")
        XCTAssertEqual(h.createdAt, local.createdAt)
        XCTAssertEqual(h.updatedAt, t0.addingTimeInterval(200))
        XCTAssertEqual(result.push, [])
    }

    func testRemoteDeletionOfANoteFolitoNeverHadIsIgnored() {
        let result = reconcile(remote: [readestHighlight(deleted: 120)])
        XCTAssertTrue(result.highlights.all.isEmpty)
        XCTAssertTrue(result.ids.isEmpty)
        XCTAssertEqual(result.push, [])
    }

    // MARK: Wire

    func testParsesARowAndBuildsAKOReaderLikePush() throws {
        let row: [String: Any] = [
            "user_id": "u", "book_hash": identity.partialMD5, "meta_hash": identity.metaHash!, "id": "k3x9a2b",
            "type": "annotation", "cfi": "epubcfi(/6/4!/4/4,/1:6,/1:15)", "xpointer0": NSNull(), "xpointer1": NSNull(),
            "page": 12, "text": "was begin", "style": "highlight", "color": "yellow", "note": "",
            "global": NSNull(), "created_at": "2026-10-01T08:00:00.000Z", "updated_at": "2026-10-29T13:53:43.877Z",
            "deleted_at": NSNull(),
        ]
        let n = try XCTUnwrap(ReadestNote.parse(row))
        XCTAssertEqual(n.id, "k3x9a2b")
        XCTAssertEqual(n.bookHash, identity.partialMD5)
        XCTAssertNil(n.xpointer0)
        XCTAssertEqual(n.page, 12)
        XCTAssertFalse(n.isDeleted)
        XCTAssertEqual(n.changedAt.timeIntervalSince1970, 1_793_282_023.877, accuracy: 0.001)
        XCTAssertNil(ReadestNote.parse(["type": "bookmark"]), "an id is required")

        var tomb = n
        tomb.deletedAt = Date(timeIntervalSince1970: 1_793_300_000.5)
        let body = tomb.pushBody()
        XCTAssertEqual(Set(body.keys), ["id", "type", "bookHash", "metaHash", "cfi", "page", "text", "style", "color",
                                        "note", "createdAt", "updatedAt", "deletedAt"])
        XCTAssertEqual((body["deletedAt"] as? NSNumber)?.int64Value, 1_793_300_000_500)
        XCTAssertEqual((body["updatedAt"] as? NSNumber)?.int64Value, 1_793_282_023_877)
        XCTAssertTrue(n.pushBody()["deletedAt"] is NSNull, "a live note says so")
    }

    func testClientPullsAndPushesNotes() async throws {
        let server = FakeReadestServer()
        let captured = NotesCapture()
        let row: [String: Any] = ["id": "k3x9a2b", "type": "bookmark", "book_hash": identity.partialMD5,
                                  "xpointer0": "/body/DocFragment[2]/body/p", "note": "",
                                  "created_at": "2026-10-01T08:00:00.000Z", "updated_at": "2026-10-01T08:00:00.000Z",
                                  "deleted_at": "2026-10-02T08:00:00.000Z"]
        let session = mockSession { r in
            guard r.url.path == "/api/sync" else { return server.handle(r) }
            let q = URLComponents(url: r.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if r.method == "GET", q.contains(where: { $0.name == "type" && $0.value == "notes" }) {
                captured.add(r)
                return (200, try! JSONSerialization.data(withJSONObject: ["books": [], "configs": [], "notes": [row]]))
            }
            if r.method == "POST" {
                captured.add(r)
                return (200, try! JSONSerialization.data(withJSONObject: ["books": [], "configs": [], "notes": [row]]))
            }
            return server.handle(r)
        }
        let creds = try await ReadestConnectorFactory().signIn(
            fields: [ReadestConnectorFactory.Key.email: server.email, ReadestConnectorFactory.Key.password: server.password],
            session: session)
        let connector = ReadestConnectorFactory().makeConnector(credentials: creds, store: InMemoryCredentialStore(creds),
                                                                session: session)
        XCTAssertTrue(connector.descriptor.capabilities.contains(.annotations))
        let notes = try XCTUnwrap(connector as? AnnotationSyncing)
        let fetched = try await notes.fetchNotes(for: identity)
        XCTAssertEqual(fetched.map(\.id), ["k3x9a2b"])
        XCTAssertTrue(fetched[0].isDeleted, "tombstones are returned")
        let get = try XCTUnwrap(captured.requests.first)
        let query = URLComponents(url: get.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }),
                       ["since": "0", "type": "notes", "book": identity.partialMD5, "meta_hash": identity.metaHash!])

        let sent = ReadestNote(id: "folito-x", type: "bookmark", bookHash: identity.partialMD5, xpointer0: "/body/p",
                               note: "", createdAt: t0, updatedAt: t0)
        let answer = try await notes.pushNotes([sent])
        XCTAssertEqual(answer.map(\.id), ["k3x9a2b"])
        let post = try XCTUnwrap(captured.requests.last)
        XCTAssertEqual(post.method, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: post.body ?? Data()) as? [String: Any])
        XCTAssertEqual((body["configs"] as? [Any])?.count, 0)
        XCTAssertEqual((body["books"] as? [Any])?.count, 0)
        XCTAssertEqual((body["notes"] as? [[String: Any]])?.first?["id"] as? String, "folito-x")
        // Nothing to send: no request.
        let before = captured.requests.count
        _ = try await notes.pushNotes([])
        XCTAssertEqual(captured.requests.count, before)
    }

    // MARK: Which books

    func testOnlyEPUBBooksThatSyncWithAServiceForNotesSyncTheirNotes() {
        let readest = ReadestConnectorFactory().descriptor
        let kosync = KOSyncConnectorFactory().descriptor
        var settings = BookSyncSettings(readestLinked: ["a", "b", "c"], epubBooks: ["a", "c"])
        XCTAssertTrue(settings.syncsAnnotations(for: "a", connector: readest))
        XCTAssertFalse(settings.syncsAnnotations(for: "b", connector: readest), "not an EPUB: percentage only")
        XCTAssertFalse(settings.syncsAnnotations(for: "a", connector: kosync), "KOReader Sync keeps no notes")
        XCTAssertFalse(settings.syncsAnnotations(for: "a", connector: nil))
        settings.switches["c"] = BookSyncSwitch(isOn: false, stamp: 1)
        XCTAssertFalse(settings.syncsAnnotations(for: "c", connector: readest), "switched off")
        settings.readestLinked = ["c"]
        XCTAssertFalse(settings.syncsAnnotations(for: "a", connector: readest), "not in the Readest library")
        settings = BookSyncSettings(readestLinked: nil, epubBooks: nil)
        XCTAssertFalse(settings.syncsAnnotations(for: "a", connector: readest), "formats unknown: no notes")

        let context = BookSyncWire.context(epubBooks: ["b", "a", ""])
        XCTAssertEqual(context[BookSyncWire.epubBooksKey] as? [String], ["a", "b"])
        XCTAssertEqual(BookSyncWire.epubBooks(from: context), ["a", "b"])
        XCTAssertNil(BookSyncWire.epubBooks(from: [:]))
        XCTAssertTrue(BookSyncWire.context(epubBooks: nil).isEmpty)
        let decoded = try? JSONDecoder().decode(BookSyncSettings.self,
                                                from: JSONEncoder().encode(BookSyncSettings(epubBooks: ["a"])))
        XCTAssertEqual(decoded?.epubBooks, ["a"])
    }
}

private final class NotesCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [MockURLProtocol.Captured] = []
    func add(_ r: MockURLProtocol.Captured) { lock.lock(); list.append(r); lock.unlock() }
    var requests: [MockURLProtocol.Captured] { lock.lock(); defer { lock.unlock() }; return list }
}
