import XCTest
import ReaderCore
@testable import FolitoWatch

/// Highlights in the reader (#165): saved from the picker's range or the VoiceOver paragraph actions, tinted per
/// block, listed newest first, opened, deleted as tombstones, sent to the iPhone and updated from it.
@MainActor
final class HighlightReaderTests: XCTestCase {
    private func book() -> ProcessedBook {
        let first = "Alice was beginning to get very tired."     // 38 characters
        let second = "So she was considering in her own mind."   // 39 characters
        let chapters = [Chapter(spineIndex: 1, title: "One",
                                blocks: [Block(text: first, xpointer: "/body/DocFragment[1]/body/p", globalOffset: 0),
                                         Block(text: second, xpointer: "/body/DocFragment[1]/body/p[2]", globalOffset: 38)])]
        return ProcessedBook(metadata: BookMetadata(title: "Book", authors: [], language: "en"), documentHash: "marks",
                             metaHash: "", chapters: chapters, totalCharacters: 77)
    }

    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "HighlightReaderTests.\(UUID().uuidString)")!
    }

    private final class Sent {
        var lists: [(String, HighlightList)] = []
    }

    private func reader(_ defaults: UserDefaults, sent: Sent = Sent(),
                        now: @escaping () -> Date = { Date() }) -> ReaderViewModel {
        let relay = HighlightRelay()
        relay.send = { sent.lists.append(($0, $1)) }
        return ReaderViewModel(book: book(), positions: PositionStore(defaults: defaults),
                               sync: SyncCoordinator(defaults: defaults, credentials: { nil }), now: now,
                               settings: defaults, highlightRelay: relay)
    }

    private func pos(_ block: Int, _ offset: Int = 0) -> BookPosition {
        BookPosition(chapterIndex: 0, blockIndex: block, characterOffset: offset)
    }

    func testSaveTintsListsAndSendsTheHighlight() throws {
        let sent = Sent()
        let d = defaults()
        let model = reader(d, sent: sent)
        guard case .added(let h)? = model.saveHighlight(HighlightRange(pos(1, 7), pos(0, 6))) else {
            return XCTFail("the passage is saved")
        }
        XCTAssertEqual(h.text, "was beginning to get very tired.\nSo she")
        XCTAssertEqual(h.chapterTitle, "One")
        XCTAssertEqual(model.highlights.items, [h])
        XCTAssertEqual(model.highlightRanges[0], [6..<38])
        XCTAssertEqual(model.highlightRanges[1], [0..<7])
        XCTAssertEqual(model.highlightCoverage(at: 0), .partial)
        XCTAssertEqual(model.highlightCoverage(at: 1), .partial)
        XCTAssertEqual(sent.lists.count, 1)
        XCTAssertEqual(sent.lists.first?.0, "marks")
        XCTAssertEqual(sent.lists.first?.1.items, [h])
        XCTAssertEqual(model.saveHighlight(HighlightRange(pos(0, 6), pos(1, 7))), .duplicate(h))
        XCTAssertEqual(sent.lists.count, 1, "nothing new to send")
        // Kept next to the reading position: a reopened reader has it.
        XCTAssertEqual(reader(d).highlights.items, [h])
    }

    func testVoiceOverParagraphActions() throws {
        let model = reader(defaults())
        guard case .added(let whole)? = model.highlightParagraph(at: 1, fromReadingLine: false) else {
            return XCTFail("the paragraph is highlighted")
        }
        XCTAssertEqual(whole.range, HighlightRange(pos(1, 0), pos(1, 39)))
        XCTAssertEqual(model.highlightCoverage(at: 1), .full)
        XCTAssertEqual(model.highlightCoverage(at: 0), .none)

        // From the reading line: the word it is in, to the end.
        model.jump(to: 0, characterOffset: 12)
        guard case .added(let toEnd)? = model.highlightParagraph(at: 0, fromReadingLine: true) else {
            return XCTFail("from the reading line to the end")
        }
        XCTAssertEqual(toEnd.start, pos(0, 10), "starts at the beginning of 'beginning'")
        XCTAssertEqual(toEnd.end, pos(0, 38))
        // Another paragraph than the reading line's: the whole of it.
        let other = reader(defaults())
        other.jump(to: 0, characterOffset: 12)
        guard case .added(let all)? = other.highlightParagraph(at: 1, fromReadingLine: true) else { return XCTFail() }
        XCTAssertEqual(all.start, pos(1, 0))

        XCTAssertTrue(model.removeHighlights(inBlock: 1))
        XCTAssertEqual(model.highlightCoverage(at: 1), .none)
        XCTAssertFalse(model.removeHighlights(inBlock: 1), "nothing left there")
        XCTAssertEqual(model.highlights.items, [toEnd])
    }

    func testListOpensAndDeletes() throws {
        var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let sent = Sent()
        let model = reader(defaults(), sent: sent, now: { clock })
        model.saveHighlight(HighlightRange(pos(1, 3), pos(1, 6)))
        clock += 60
        model.saveHighlight(HighlightRange(pos(0, 0), pos(0, 5)))
        XCTAssertEqual(model.highlights.items.map(\.start.blockIndex), [0, 1], "newest first")

        let older = try XCTUnwrap(model.highlights.items.last)
        model.jump(to: older)
        XCTAssertEqual(model.currentIndex, 1)
        XCTAssertEqual(model.localPercentage, 41.0 / 77, accuracy: 1e-9, "the passage's first word, not its block's top")

        clock += 60
        model.deleteHighlights(atOffsets: IndexSet(integer: 0))
        XCTAssertEqual(model.highlights.items, [older])
        XCTAssertNil(model.highlightRanges[0])
        model.deleteHighlight(id: older.id)
        XCTAssertTrue(model.highlights.isEmpty)
        XCTAssertEqual(model.highlights.all.count, 2, "tombstones are kept for the iPhone")
        XCTAssertEqual(sent.lists.last?.1.all.filter(\.isDeleted).count, 2, "the deletions are sent")
    }

    func testPickerStartsAtTheReadingLine() throws {
        let model = reader(defaults())
        model.jump(to: 1, characterOffset: 8)
        model.beginHighlight(at: model.currentIndex, characterOffset: model.currentOffset)
        let target = try XCTUnwrap(model.highlightTarget)
        XCTAssertEqual(target.selection.segments.map(\.blockIndex), [1])
        XCTAssertEqual(target.selection.currentWord, "was")
        model.highlightTarget = nil
        model.beginHighlight(at: 0)
        XCTAssertEqual(model.highlightTarget?.selection.segments.map(\.blockIndex), [0, 1], "it may run into the next paragraph")
        XCTAssertEqual(model.highlightTarget?.selection.currentWord, "Alice")
    }

    func testPickerModelSetsStartThenSaves() throws {
        var selection = HighlightSelection(segments: HighlightSelection.segments(in: book(), from: pos(0)))
        selection.setCursor(1)
        let spy = HighlightSpyHaptics()
        let picker = HighlightPickerModel(selection: selection, haptics: spy)
        XCTAssertFalse(picker.isChoosingEnd)
        XCTAssertNil(picker.rangeToSave, "nothing to save before the start is set")
        XCTAssertTrue(picker.accessibilityValue.hasPrefix("was"), picker.accessibilityValue)
        picker.confirmStart()
        XCTAssertTrue(picker.isChoosingEnd)
        picker.crown = 3.4
        XCTAssertEqual(picker.selection.cursor, 3, "the crown moves the cursor to the nearest word")
        XCTAssertTrue(picker.step(1))
        XCTAssertEqual(picker.crown, 4)
        XCTAssertEqual(picker.selection.selectedWordCount, 4)
        XCTAssertEqual(picker.rangeToSave, HighlightRange(pos(0, 6), pos(0, 26)))
        XCTAssertEqual(spy.events, [.highlightStartSet, .cursorMoved])
        XCTAssertNotNil(picker.attributedContext())
    }

    func testTheIPhonesCopyIsShownWhileReading() throws {
        let d = defaults()
        let model = reader(d)
        let other = try XCTUnwrap(Highlight.make(from: pos(1, 0), to: pos(1, 5), in: book(), chapterTitle: "One",
                                                 createdAt: Date()))
        PositionStore(defaults: d).highlights.merge(HighlightList([other]), documentHash: "marks")
        model.highlightsMerged(documentHash: "elsewhere")
        XCTAssertTrue(model.highlights.isEmpty, "another book's change is ignored")
        model.highlightsMerged(documentHash: "marks")
        XCTAssertEqual(model.highlights.items, [other])
        XCTAssertEqual(model.highlightRanges[1], [0..<5])
    }

    func testOverlappingHighlightsAreTintedOnce() {
        var list = HighlightList()
        let b = book()
        list.add(Highlight.make(from: pos(0, 0), to: pos(0, 10), in: b, chapterTitle: nil, createdAt: Date())!)
        list.add(Highlight.make(from: pos(0, 6), to: pos(0, 20), in: b, chapterTitle: nil, createdAt: Date())!)
        list.add(Highlight.make(from: pos(0, 30), to: pos(0, 38), in: b, chapterTitle: nil, createdAt: Date())!)
        XCTAssertEqual(ReaderViewModel.tintedRanges(list, in: b, flat: FlatBook(b))[0], [0..<20, 30..<38])
    }

    func testDeletingTheBookOrResetRemovesHighlights() {
        let d = defaults()
        let model = reader(d)
        model.saveHighlight(HighlightRange(pos(0, 0), pos(0, 5)))
        let positions = PositionStore(defaults: d)
        positions.remove("marks")
        XCTAssertTrue(positions.highlights.load(documentHash: "marks").all.isEmpty)
        model.saveHighlight(HighlightRange(pos(0, 6), pos(0, 9)))
        positions.removeAll()
        XCTAssertTrue(positions.highlights.all().isEmpty)
    }
}

private final class HighlightSpyHaptics: HapticPlaying {
    private(set) var events: [HapticEvent] = []
    func play(_ event: HapticEvent) { events.append(event) }
}
