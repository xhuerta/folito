import XCTest
import ReaderCore
@testable import FolitoWatch

/// Bookmarks and highlights with Readest (#70): when the watch syncs a book's notes, what it saves, shows and
/// sends, and the books it leaves alone.
@MainActor
final class ReadestNotesSyncTests: XCTestCase {
    /// Readest-like: progress plus notes, kept in memory; records pushes; can fail.
    private final class NotesService: SyncConnector, AnnotationSyncing, @unchecked Sendable {
        let lock = NSLock()
        var notes: [ReadestNote] = []
        var pushed: [[ReadestNote]] = []
        var fetches = 0
        var fails = false
        var descriptor: SyncConnectorDescriptor { ReadestConnectorFactory().descriptor }
        func authorize() async throws {}
        func fetchProgress(for book: BookIdentity) async throws -> ReadingPosition? { nil }
        func pushProgress(_ position: ReadingPosition, for book: BookIdentity) async throws {}
        func fetchNotes(for book: BookIdentity) async throws -> [ReadestNote] {
            try lock.withLock {
                fetches += 1
                if fails { throw URLError(.notConnectedToInternet) }
                return notes
            }
        }
        func pushNotes(_ sent: [ReadestNote]) async throws -> [ReadestNote] {
            lock.withLock {
                pushed.append(sent)
                for n in sent { notes.removeAll { $0.id == n.id }; notes.append(n) }
                return sent
            }
        }
    }

    private let bookHash = "5d41402abc4b2a76b9719d911017c592"

    private func book() -> ProcessedBook {
        let text = "Alice was beginning to get very tired of sitting by her sister."
        let chapters = [Chapter(spineIndex: 2, title: "One",
                                blocks: [Block(text: text, xpointer: "/body/DocFragment[2]/body/p", globalOffset: 0),
                                         Block(text: text, xpointer: "/body/DocFragment[2]/body/p[2]", globalOffset: text.count)])]
        return ProcessedBook(metadata: BookMetadata(title: "Alice", authors: []), documentHash: bookHash,
                             metaHash: "7d793037a0760186574b0282f2f435e7", chapters: chapters,
                             totalCharacters: text.count * 2)
    }

    private struct Rig {
        let defaults: UserDefaults
        let service: NotesService
        let sync: SyncCoordinator
        let positions: PositionStore
    }

    private func rig(epub: Bool = true, switchedOn: Bool = true) -> Rig {
        let defaults = UserDefaults(suiteName: "ReadestNotesSyncTests.\(UUID().uuidString)")!
        let service = NotesService()
        let sync = SyncCoordinator(defaults: defaults, connector: { service })
        sync.applyRemote(switches: switchedOn ? nil : [bookHash: BookSyncSwitch(isOn: false, stamp: 1)],
                         readestLinked: [bookHash], epubBooks: epub ? [bookHash] : [])
        return Rig(defaults: defaults, service: service, sync: sync, positions: PositionStore(defaults: defaults))
    }

    private func reader(_ rig: Rig) -> ReaderViewModel {
        ReaderViewModel(book: book(), positions: rig.positions, sync: rig.sync, settings: rig.defaults,
                        highlightRelay: HighlightRelay())
    }

    func testOpeningABookTakesReadestHighlightsAndSendsLocalBookmarks() async throws {
        let rig = rig()
        rig.service.notes = [ReadestNote(id: "k3x9a2b", type: "annotation", bookHash: bookHash,
                                         xpointer0: "/body/DocFragment[2]/body/p[2]/text().6",
                                         xpointer1: "/body/DocFragment[2]/body/p[2]/text().15", text: "was begin",
                                         style: "highlight", color: "yellow", note: "",
                                         createdAt: Date(timeIntervalSince1970: 1_790_000_000),
                                         updatedAt: Date(timeIntervalSince1970: 1_790_000_100))]
        let relay = HighlightRelay()
        var relayed: [HighlightList] = []
        relay.send = { _, list in relayed.append(list) }
        let model = ReaderViewModel(book: book(), positions: rig.positions, sync: rig.sync, settings: rig.defaults,
                                    highlightRelay: relay)
        model.jump(to: 0, characterOffset: 10)
        _ = model.addBookmark()
        await model.syncOnOpen()

        XCTAssertEqual(model.highlights.items.map(\.text), ["was begin"], "shown at once")
        XCTAssertEqual(rig.positions.highlights.load(documentHash: bookHash).count, 1, "and saved")
        XCTAssertEqual(relayed.last?.count, 1, "the iPhone gets Readest's highlight too")
        let sent = try XCTUnwrap(rig.service.pushed.last)
        XCTAssertEqual(sent.map(\.type), ["bookmark"])
        XCTAssertEqual(sent.first?.xpointer0, "/body/DocFragment[2]/body/p/text().10")
        let ids = rig.positions.readestNoteIDs.load(documentHash: bookHash)
        XCTAssertEqual(ids.noteIDs(for: model.highlights.items[0].id), ["k3x9a2b"])
    }

    func testChangesWhileReadingGoUpWhenTheBookIsClosed() async throws {
        let rig = rig()
        let model = reader(rig)
        await model.syncOnOpen()
        XCTAssertEqual(rig.service.fetches, 1)
        XCTAssertEqual(rig.service.pushed.count, 0, "nothing to send")
        XCTAssertNotNil(model.saveHighlight(HighlightRange(BookPosition(chapterIndex: 0, blockIndex: 0, characterOffset: 0),
                                                           BookPosition(chapterIndex: 0, blockIndex: 0, characterOffset: 5))))
        XCTAssertTrue(model.annotationsChanged)
        model.leave()
        for _ in 0..<50 where rig.service.pushed.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        let sent = try XCTUnwrap(rig.service.pushed.last)
        XCTAssertEqual(sent.map(\.text), ["Alice"])
        XCTAssertEqual(sent.first?.id, ReadestNoteID.own(model.highlights.items[0].id))

        // Deleting it sends a tombstone the next time.
        model.deleteHighlight(id: model.highlights.items[0].id)
        await model.syncAnnotations()
        XCTAssertNotNil(rig.service.pushed.last?.first?.deletedAt)
    }

    func testBooksThatDoNotSyncNotesAreLeftAlone() async {
        for rig in [rig(epub: false), rig(switchedOn: false)] {
            let model = reader(rig)
            _ = model.addBookmark()
            await model.syncAnnotations()
            XCTAssertEqual(rig.service.fetches, 0, "no request for a book whose notes do not sync")
        }
        // Formats unknown (an iPhone that has not reported them): no notes either.
        let unknown = rig()
        unknown.sync.applyRemote(switches: nil, readestLinked: [bookHash], epubBooks: nil)
        XCTAssertFalse(unknown.sync.syncsAnnotations(bookHash))
    }

    func testAFailedFetchChangesNothing() async {
        let rig = rig()
        rig.service.fails = true
        let model = reader(rig)
        _ = model.addBookmark()
        let outcome = await rig.sync.syncAnnotations(book: model.bookIdentity, processed: book(),
                                                     highlights: rig.positions.highlights,
                                                     bookmarks: rig.positions.bookmarks,
                                                     noteIDs: rig.positions.readestNoteIDs)
        XCTAssertNil(outcome)
        XCTAssertTrue(rig.service.pushed.isEmpty)
        XCTAssertEqual(rig.sync.status, .idle, "quiet: the reader's sync glyph is not touched")
    }
}
