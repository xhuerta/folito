import XCTest
import ReaderCore
@testable import Folito

/// The iPhone's copy of the watch's highlights (#165): merged from the watch, deleted here as tombstones that go
/// back to the watch, removed with the book, and the place line of the book details.
@MainActor
final class HighlightsTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func store() -> HighlightStore {
        HighlightStore(defaults: UserDefaults(suiteName: "HighlightsTests.\(UUID().uuidString)")!)
    }

    private func highlight(_ block: Int, at seconds: TimeInterval, chapter: String? = "One") -> Highlight {
        Highlight(documentHash: "book", start: BookPosition(chapterIndex: 0, blockIndex: block),
                  end: BookPosition(chapterIndex: 0, blockIndex: block, characterOffset: 5), text: "Alice \(block)",
                  chapterTitle: chapter, percentage: 0.25, createdAt: t0.addingTimeInterval(seconds))
    }

    func testMergeFromTheWatchAndDeleteBack() {
        let store = store()
        let model = HighlightsModel(store: store)
        var sent: [(String, HighlightList)] = []
        model.onLocalChange = { sent.append(($0, $1)) }
        let a = highlight(1, at: 1), b = highlight(2, at: 2)
        XCTAssertTrue(model.merge(HighlightList([a, b]), documentHash: "book"))
        XCTAssertFalse(model.merge(HighlightList([a, b]), documentHash: "book"), "the same copy again changes nothing")
        XCTAssertEqual(model.highlights(for: "book"), [b, a], "newest first")
        XCTAssertTrue(sent.isEmpty, "nothing is echoed back to the watch")

        model.delete(id: a.id, documentHash: "book", at: t0.addingTimeInterval(100))
        XCTAssertEqual(model.highlights(for: "book"), [b])
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.1.highlight(id: a.id)?.isDeleted, true, "the tombstone goes to the watch")
        // The watch's older copy does not bring it back.
        XCTAssertFalse(model.merge(HighlightList([a, b]), documentHash: "book"))
        XCTAssertEqual(HighlightsModel(store: store).highlights(for: "book"), [b], "kept across launches")

        model.removeBook(documentHash: "book")
        XCTAssertTrue(model.highlights(for: "book").isEmpty)
        XCTAssertTrue(store.all().isEmpty)
    }

    func testPlaceLine() {
        let withChapter = BookHighlightsSection.place(highlight(1, at: 0))
        XCTAssertTrue(withChapter.hasPrefix("One"), withChapter)
        XCTAssertTrue(withChapter.contains("25"), withChapter)
        XCTAssertEqual(BookHighlightsSection.place(highlight(1, at: 0, chapter: nil)), DisplayFormat.percent(0.25))
    }
}
