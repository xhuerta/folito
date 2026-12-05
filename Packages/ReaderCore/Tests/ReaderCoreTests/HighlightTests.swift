import XCTest
@testable import ReaderCore

/// Highlights (#165): the range model, making one from a book, the per-book list and its persistence, the merge
/// the iPhone and (later) Readest rely on, the word-by-word selection, CFI ranges and the reader's tint colours.
final class HighlightTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// One chapter (spine item 2) with the given (text, XPointer path below `<body>`) blocks.
    private func book(_ blocks: [(String, String)], hash: String = "doc") -> ProcessedBook {
        var offset = 0
        var built: [Block] = []
        for (text, path) in blocks {
            built.append(Block(text: text, xpointer: "/body/DocFragment[2]/body/\(path)", globalOffset: offset))
            offset += text.count
        }
        return ProcessedBook(metadata: BookMetadata(title: "Alice", authors: []), documentHash: hash, metaHash: "",
                             chapters: [Chapter(spineIndex: 2, title: "Down the Rabbit-Hole", blocks: built)],
                             totalCharacters: offset)
    }

    private var alice: ProcessedBook {
        book([("Chapter One", "h1"),
              ("Alice was beginning to get very tired.", "p"),
              ("So she was considering in her own mind.", "p[2]"),
              ("Suddenly a White Rabbit ran close by her.", "p[3]")])
    }

    private func pos(_ block: Int, _ offset: Int = 0) -> BookPosition {
        BookPosition(chapterIndex: 0, blockIndex: block, characterOffset: offset)
    }

    private func mark(_ block: Int, _ from: Int, _ to: Int, at seconds: TimeInterval = 0, id: UUID = UUID()) -> Highlight {
        Highlight(id: id, documentHash: "doc", start: pos(block, from), end: pos(block, to), text: "t\(block)",
                  chapterTitle: "One", percentage: Double(block) / 10, createdAt: t0.addingTimeInterval(seconds))
    }

    // MARK: Range

    func testRangeIsNormalized() {
        let r = HighlightRange(pos(2, 5), pos(1, 9))
        XCTAssertEqual(r.start, pos(1, 9))
        XCTAssertEqual(r.end, pos(2, 5))
        XCTAssertFalse(r.isEmpty)
        XCTAssertTrue(HighlightRange(pos(1, 3), pos(1, 3)).isEmpty)
        // The ends of a highlight made backwards are put in order, XPointers with them.
        let h = Highlight(documentHash: "d", start: pos(2, 5), end: pos(1, 9), startXPointer: "b", endXPointer: "a",
                          text: "x", chapterTitle: nil, percentage: 0, createdAt: t0)
        XCTAssertEqual(h.start, pos(1, 9))
        XCTAssertEqual(h.end, pos(2, 5))
        XCTAssertEqual(h.startXPointer, "a")
        XCTAssertEqual(h.endXPointer, "b")
        XCTAssertEqual(h.updatedAt, t0, "a new highlight was last changed when it was made")
    }

    func testIntersections() {
        let r = HighlightRange(pos(1, 6), pos(3, 4))
        XCTAssertNil(r.characterRange(chapterIndex: 0, blockIndex: 0, textLength: 11))
        XCTAssertEqual(r.characterRange(chapterIndex: 0, blockIndex: 1, textLength: 38), 6..<38)
        XCTAssertEqual(r.characterRange(chapterIndex: 0, blockIndex: 2, textLength: 39), 0..<39)
        XCTAssertEqual(r.characterRange(chapterIndex: 0, blockIndex: 3, textLength: 41), 0..<4)
        XCTAssertNil(r.characterRange(chapterIndex: 0, blockIndex: 4, textLength: 10))
        XCTAssertNil(r.characterRange(chapterIndex: 1, blockIndex: 2, textLength: 10), "another chapter")
        XCTAssertTrue(r.covers(chapterIndex: 0, blockIndex: 2, textLength: 39))
        XCTAssertFalse(r.covers(chapterIndex: 0, blockIndex: 1, textLength: 38))
        // Words: one before the start, one across it, one after the end.
        XCTAssertFalse(r.intersects(0..<5, chapterIndex: 0, blockIndex: 1, textLength: 38))
        XCTAssertTrue(r.intersects(4..<9, chapterIndex: 0, blockIndex: 1, textLength: 38))
        XCTAssertFalse(r.intersects(4..<9, chapterIndex: 0, blockIndex: 3, textLength: 41))
        XCTAssertTrue(r.intersects(0..<2, chapterIndex: 0, blockIndex: 3, textLength: 41))
        // An end at offset 0 of a block touches it but covers nothing there.
        let toStart = HighlightRange(pos(1, 6), pos(2, 0))
        XCTAssertTrue(toStart.touches(chapterIndex: 0, blockIndex: 2))
        XCTAssertFalse(toStart.intersects(chapterIndex: 0, blockIndex: 2, textLength: 39))
        // Offsets past a shorter block are clamped.
        XCTAssertEqual(HighlightRange(pos(1, 30), pos(1, 90)).characterRange(chapterIndex: 0, blockIndex: 1, textLength: 38), 30..<38)
    }

    // MARK: Making a highlight

    func testMakeTakesTextXPointersAndPercentageFromTheBook() throws {
        let h = try XCTUnwrap(Highlight.make(from: pos(2, 7), to: pos(1, 6), in: alice, chapterTitle: " One ", createdAt: t0))
        XCTAssertEqual(h.start, pos(1, 6))
        XCTAssertEqual(h.end, pos(2, 7))
        XCTAssertEqual(h.documentHash, "doc")
        XCTAssertEqual(h.text, "was beginning to get very tired.\nSo she")
        XCTAssertEqual(h.startXPointer, "/body/DocFragment[2]/body/p/text().6")
        XCTAssertEqual(h.endXPointer, "/body/DocFragment[2]/body/p[2]/text().7")
        XCTAssertEqual(h.percentage, Double(11 + 6) / Double(alice.totalCharacters), accuracy: 1e-9)
        XCTAssertEqual(h.chapterTitle, "One")
        XCTAssertFalse(h.isDeleted)
        XCTAssertEqual(h.snippet, "was beginning to get very tired. So she")

        XCTAssertNil(Highlight.make(from: pos(1, 4), to: pos(1, 4), in: alice, chapterTitle: nil, createdAt: t0),
                     "nothing selected")
        XCTAssertNil(Highlight.make(from: pos(1, 5), to: pos(1, 6), in: alice, chapterTitle: nil, createdAt: t0),
                     "only a space")
        XCTAssertNil(Highlight.make(from: pos(9), to: pos(1, 6), in: alice, chapterTitle: nil, createdAt: t0))
        let clamped = try XCTUnwrap(Highlight.make(from: pos(1, 32), to: pos(1, 500), in: alice, chapterTitle: nil, createdAt: t0))
        XCTAssertEqual(clamped.end, pos(1, 38))
        XCTAssertEqual(clamped.text, "tired.")
    }

    func testLongPassagesAreCut() {
        let long = String(repeating: "word ", count: 1000)
        let b = book([(long, "p")])
        let h = Highlight.make(from: pos(0), to: pos(0, long.count), in: b, chapterTitle: nil, createdAt: t0)
        XCTAssertEqual(h?.text.count, Highlight.maxTextLength + 1)
        XCTAssertEqual(h?.text.last, "…")
    }

    // MARK: List

    func testNewestFirstAndDuplicates() {
        var list = HighlightList()
        let a = mark(1, 0, 5, at: 10), b = mark(2, 0, 5, at: 30), c = mark(3, 0, 5, at: 20)
        list.add(a); list.add(b); list.add(c)
        XCTAssertEqual(list.items.map(\.id), [b.id, c.id, a.id])
        XCTAssertEqual(list.add(mark(1, 0, 5, at: 99)), .duplicate(a), "the same passage is not highlighted twice")
        if case .duplicate = list.add(mark(1, 0, 6, at: 99)) { XCTFail("another passage is a new highlight") }
        XCTAssertEqual(list.count, 4)
        // Same id twice in stored data: the newer copy is kept.
        let id = UUID()
        var newer = mark(4, 0, 2, at: 1, id: id)
        newer.updatedAt = t0.addingTimeInterval(50)
        XCTAssertEqual(HighlightList([mark(4, 0, 2, at: 1, id: id), newer]).all, [newer])
    }

    func testDeleteLeavesATombstone() {
        let a = mark(1, 0, 5, at: 1), b = mark(2, 0, 5, at: 2), c = mark(3, 0, 5, at: 3)
        var list = HighlightList([a, b, c])
        XCTAssertTrue(list.remove(id: b.id, at: t0.addingTimeInterval(100)))
        XCTAssertFalse(list.remove(id: b.id, at: t0.addingTimeInterval(200)), "already deleted")
        XCTAssertEqual(list.items.map(\.id), [c.id, a.id])
        XCTAssertEqual(list.all.count, 3)
        let tomb = list.highlight(id: b.id)
        XCTAssertEqual(tomb?.isDeleted, true)
        XCTAssertEqual(tomb?.updatedAt, t0.addingTimeInterval(100))
        list.remove(atOffsets: IndexSet([0, 9]), at: t0.addingTimeInterval(300))
        XCTAssertEqual(list.items.map(\.id), [a.id], "swipe to delete removes the visible row at that offset")
        XCTAssertEqual(list.count, 1)
        // A deleted passage can be highlighted again (a new id).
        if case .duplicate = list.add(mark(2, 0, 5, at: 400)) { XCTFail("the deleted passage is free again") }
        // A clock behind the highlight's own stamp still makes the tombstone newer.
        var future = mark(5, 0, 3, at: 1000)
        future.updatedAt = t0.addingTimeInterval(5000)
        var l2 = HighlightList([future])
        l2.remove(id: future.id, at: t0)
        XCTAssertGreaterThan(l2.highlight(id: future.id)!.updatedAt, future.updatedAt)
    }

    func testHighlightsInABlock() {
        let list = HighlightList([mark(1, 0, 5), Highlight(documentHash: "doc", start: pos(1, 30), end: pos(3, 2), text: "x",
                                                            chapterTitle: nil, percentage: 0, createdAt: t0)])
        XCTAssertEqual(list.highlights(inChapter: 0, block: 1, textLength: 38).count, 2)
        XCTAssertEqual(list.highlights(inChapter: 0, block: 2, textLength: 39).count, 1)
        XCTAssertEqual(list.highlights(inChapter: 0, block: 0, textLength: 11).count, 0)
    }

    func testMergeByTimestampWithTombstones() {
        let shared = mark(1, 0, 5, at: 1)
        var watch = HighlightList([shared, mark(2, 0, 5, at: 2)])
        var phone = HighlightList([shared])
        // The phone deletes the shared one later; the watch adds one more.
        phone.remove(id: shared.id, at: t0.addingTimeInterval(60))
        watch.add(mark(3, 0, 5, at: 70))
        XCTAssertTrue(watch.merge(phone))
        XCTAssertTrue(phone.merge(watch))
        XCTAssertEqual(watch, phone, "both sides end up with the same list")
        XCTAssertEqual(watch.count, 2)
        XCTAssertEqual(watch.highlight(id: shared.id)?.isDeleted, true)
        XCTAssertFalse(watch.merge(phone), "merging the same copy again changes nothing")
        // An older copy does not bring a deleted highlight back.
        XCTAssertFalse(watch.merge(HighlightList([shared])))
        XCTAssertEqual(watch.count, 2)
        // A tie: the deletion wins.
        var tied = shared
        tied.isDeleted = true
        var local = HighlightList([shared])
        XCTAssertTrue(local.merge(HighlightList([tied])))
        XCTAssertTrue(local.isEmpty)
        var other = HighlightList([tied])
        XCTAssertFalse(other.merge(HighlightList([shared])))
    }

    // MARK: Persistence

    func testEncodeDecodeRoundTrip() throws {
        var list = HighlightList([try XCTUnwrap(Highlight.make(from: pos(1, 0), to: pos(2, 5), in: alice,
                                                               chapterTitle: "One", createdAt: t0)),
                                  mark(3, 2, 9, at: 5)])
        list.remove(id: list.items[0].id, at: t0.addingTimeInterval(9))
        let data = try JSONEncoder().encode(list)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, HighlightList.formatVersion)
        XCTAssertEqual(try JSONDecoder().decode(HighlightList.self, from: data), list)
    }

    func testDecodingIsLenient() throws {
        let id = UUID().uuidString
        let json = """
        {"version": 7, "future": 1, "highlights": [
          {"id": "\(id)", "start": {"chapterIndex": 0, "blockIndex": 3, "characterOffset": 4},
           "end": {"chapterIndex": 0, "blockIndex": 1}, "percentage": -2, "colour": "pink"},
          {"id": "nope", "start": {"chapterIndex": 0, "blockIndex": 1}, "end": {"chapterIndex": 0, "blockIndex": 2}},
          {"id": "\(UUID().uuidString)", "start": {"chapterIndex": 0, "blockIndex": 1}}
        ]}
        """
        let list = try JSONDecoder().decode(HighlightList.self, from: Data(json.utf8))
        XCTAssertEqual(list.all.count, 1, "entries that cannot be read are skipped, the rest kept")
        let h = try XCTUnwrap(list.items.first)
        XCTAssertEqual(h.id.uuidString, id)
        XCTAssertEqual(h.start, pos(1), "ends stored backwards are put in order")
        XCTAssertEqual(h.end, pos(3, 4))
        XCTAssertEqual(h.percentage, 0)
        XCTAssertEqual(h.text, "")
        XCTAssertEqual(h.documentHash, "")
        XCTAssertFalse(h.isDeleted)
        XCTAssertNil(h.startXPointer)
        XCTAssertTrue(try JSONDecoder().decode(HighlightList.self, from: Data("{}".utf8)).isEmpty)
    }

    func testStoreKeepsHighlightsPerBook() {
        let name = "HighlightTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = HighlightStore(defaults: defaults)
        XCTAssertTrue(store.load(documentHash: "a").isEmpty)
        let a1 = mark(1, 0, 4, at: 1), a2 = mark(2, 0, 4, at: 2), b1 = mark(1, 0, 4, at: 3)
        XCTAssertEqual(store.add(a1, documentHash: "a"), .added(a1))
        store.add(a2, documentHash: "a")
        XCTAssertEqual(store.add(mark(1, 0, 4, at: 9), documentHash: "a"), .duplicate(a1))
        store.add(b1, documentHash: "b")

        let reopened = HighlightStore(defaults: defaults)
        XCTAssertEqual(reopened.load(documentHash: "a").items, [a2, a1])
        let after = reopened.remove(id: a2.id, documentHash: "a", at: t0.addingTimeInterval(10))
        XCTAssertEqual(after.items, [a1])
        XCTAssertEqual(store.load(documentHash: "a").all.count, 2, "the tombstone is stored")
        XCTAssertNil(store.merge(after, documentHash: "a"), "nothing new")
        XCTAssertNotNil(store.merge(HighlightList([mark(4, 0, 2, at: 20)]), documentHash: "a"))
        XCTAssertEqual(store.load(documentHash: "a").count, 2)

        store.remove(documentHash: "b")
        XCTAssertTrue(store.load(documentHash: "b").isEmpty)
        XCTAssertFalse(store.load(documentHash: "a").isEmpty, "deleting one book keeps the others' highlights")
        defaults.set(1, forKey: "position.a")
        store.removeAll()
        XCTAssertTrue(store.all().isEmpty)
        XCTAssertEqual(defaults.integer(forKey: "position.a"), 1, "Reset of highlights touches nothing else")

        defaults.set(Data("garbage".utf8), forKey: HighlightStore.key)
        XCTAssertTrue(store.load(documentHash: "a").isEmpty, "unreadable data reads as no highlights")
        XCTAssertEqual(store.add(a1, documentHash: "a"), .added(a1), "and is replaced by the next save")
    }

    func testWireMessage() throws {
        var list = HighlightList([mark(1, 0, 4, at: 1), mark(2, 0, 4, at: 2)])
        list.remove(id: list.items[0].id, at: t0.addingTimeInterval(5))
        let message = HighlightsWire.message(documentHash: "doc", list: list)
        XCTAssertEqual(message["type"] as? String, "highlights")
        XCTAssertEqual(message["documentHash"] as? String, "doc")
        XCTAssertTrue(message["highlights"] is String, "a property-list value")
        let decoded = try XCTUnwrap(HighlightsWire.decode(from: message))
        XCTAssertEqual(decoded.documentHash, "doc")
        XCTAssertEqual(decoded.list, list, "tombstones travel too")

        var foreign = mark(3, 0, 4)
        foreign.documentHash = "other"
        var anonymous = mark(4, 0, 4)
        anonymous.documentHash = ""
        let mixed = HighlightsWire.decode(from: HighlightsWire.message(documentHash: "doc", list: HighlightList([foreign, anonymous])))
        XCTAssertEqual(mixed?.list.all.map(\.id), [anonymous.id], "another book's entries are dropped")
        XCTAssertEqual(mixed?.list.all.first?.documentHash, "doc")
        XCTAssertNil(HighlightsWire.decode(from: ["type": "book_removed", "documentHash": "doc"]))
        XCTAssertNil(HighlightsWire.decode(from: ["type": "highlights", "documentHash": "doc", "highlights": "nope"]))
        XCTAssertNil(HighlightsWire.decode(from: ["type": "highlights", "highlights": "{}"]))
    }

    // MARK: Where a highlight lands

    func testSameBookResolvesToTheStoredRange() throws {
        let h = try XCTUnwrap(Highlight.make(from: pos(1, 6), to: pos(2, 7), in: alice, chapterTitle: nil, createdAt: t0))
        XCTAssertEqual(h.resolvedRange(in: alice), HighlightRange(pos(1, 6), pos(2, 7)))
    }

    /// The iPhone sends the book again and it is processed into other blocks (an illustration before the text):
    /// the highlight still covers the same words.
    func testHighlightSurvivesTheBookBeingSentAgain() throws {
        let h = try XCTUnwrap(Highlight.make(from: pos(1, 6), to: pos(2, 7), in: alice, chapterTitle: nil, createdAt: t0))
        let name = "HighlightTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        HighlightStore(defaults: defaults).add(h, documentHash: alice.documentHash)

        let resent = book([("[Illustration]", "div"),
                           ("Chapter One", "h1"),
                           ("Alice was beginning to get very tired.", "p"),
                           ("So she was considering in her own mind.", "p[2]"),
                           ("Suddenly a White Rabbit ran close by her.", "p[3]")])
        let stored = try XCTUnwrap(HighlightStore(defaults: defaults).load(documentHash: resent.documentHash).items.first)
        let range = try XCTUnwrap(stored.resolvedRange(in: resent))
        XCTAssertEqual(range, HighlightRange(pos(2, 6), pos(3, 7)))
        XCTAssertEqual(Highlight.text(of: range, in: resent), h.text)
    }

    func testWithoutMatchingXPointersTheStoredRangeOrNothing() {
        var h = mark(1, 4, 9)
        XCTAssertEqual(h.resolvedRange(in: alice), HighlightRange(pos(1, 4), pos(1, 9)))
        h.startXPointer = "/body/DocFragment[9]/body/p"
        h.endXPointer = "/body/DocFragment[2]/body/p/text().9"
        XCTAssertEqual(h.resolvedRange(in: alice), HighlightRange(pos(1, 4), pos(1, 9)),
                       "one end that does not resolve falls back to the stored positions")
        h.end = pos(40, 1)
        XCTAssertNil(h.resolvedRange(in: alice), "no such block: the caller uses the percentage")
    }

    // MARK: Selection

    func testSelectionStartThenEnd() throws {
        let segments = HighlightSelection.segments(in: alice, from: pos(1))
        XCTAssertEqual(segments.map(\.blockIndex), [1, 2, 3])
        var s = HighlightSelection(segments: segments, startCharacterOffset: 6)
        XCTAssertEqual(s.phase, .start)
        XCTAssertEqual(s.currentWord, "was", "starts on the word at the reading line")
        XCTAssertEqual(s.selectedWordCount, 1)
        XCTAssertFalse(s.step(0))
        s.confirmStart()
        XCTAssertEqual(s.phase, .end)
        // Across the end of the paragraph into the next one.
        for _ in 0..<7 { s.step(1) }
        XCTAssertEqual(s.currentWord, "she")
        XCTAssertEqual(s.selectedWordCount, 8)
        let range = try XCTUnwrap(s.range)
        XCTAssertEqual(range, HighlightRange(pos(1, 6), pos(2, 6)))
        XCTAssertEqual(Highlight.text(of: range, in: alice), "was beginning to get very tired.\nSo she")

        // Backwards from the start word: the range is normalized.
        s.setCursor(0)
        XCTAssertEqual(s.currentWord, "Alice")
        XCTAssertEqual(s.range, HighlightRange(pos(1, 0), pos(1, 9)))
        s.backToStart()
        XCTAssertEqual(s.phase, .start)
        XCTAssertEqual(s.currentWord, "was", "back on the start word chosen before")
        XCTAssertFalse(s.setCursor(-5) && s.cursor != 0)
        XCTAssertEqual(s.cursor, 0)
        s.setCursor(999)
        XCTAssertFalse(s.canStepForward)
        XCTAssertEqual(s.currentWord, "her")
    }

    func testSelectionSkipsPicturesAndStaysInTheChapter() {
        var blocks = alice.chapters[0].blocks
        blocks.insert(Block(text: "", xpointer: "/body/DocFragment[2]/body/img", globalOffset: 11,
                            image: BlockImage(id: "i", alt: "A rabbit")), at: 2)
        let b = ProcessedBook(metadata: alice.metadata, documentHash: "doc", metaHash: "",
                              chapters: [Chapter(spineIndex: 2, title: nil, blocks: blocks),
                                         Chapter(spineIndex: 3, title: nil, blocks: [Block(text: "Next", xpointer: "/body/DocFragment[3]/body/p", globalOffset: 99)])],
                              totalCharacters: 120)
        XCTAssertEqual(HighlightSelection.segments(in: b, from: pos(1)).map(\.blockIndex), [1, 3, 4])
        XCTAssertEqual(HighlightSelection.segments(in: b, from: pos(1), maxBlocks: 2).map(\.blockIndex), [1, 3])
        XCTAssertTrue(HighlightSelection.segments(in: b, from: pos(30)).isEmpty)
        let empty = HighlightSelection(segments: [])
        XCTAssertFalse(empty.hasWords)
        XCTAssertNil(empty.range)
        XCTAssertNil(empty.context())
    }

    func testSelectionContextShowsTheSelectionGrowing() throws {
        var s = HighlightSelection(segments: [.init(chapterIndex: 0, blockIndex: 0, text: "one two three four five six")])
        s.setCursor(1)
        s.confirmStart()
        s.step(2)
        let c = try XCTUnwrap(s.context(radius: 2))
        XCTAssertEqual(c.runs.map(\.text), ["two three ", "four", " five six"],
                       "the space between two selected words is selected too")
        XCTAssertEqual(c.runs.map(\.isSelected), [true, true, false])
        XCTAssertEqual(c.runs.map(\.isCursor), [false, true, false])
        XCTAssertTrue(c.hasMoreBefore)
        XCTAssertFalse(c.hasMoreAfter)
        s.setCursor(5)
        let far = try XCTUnwrap(s.context(radius: 1))
        XCTAssertTrue(far.hasMoreBefore)
        XCTAssertEqual(far.runs.map(\.text), ["five ", "six"])
        XCTAssertEqual(far.runs.map(\.isSelected), [true, true])
    }

    func testSelectionOffsetsAreCharactersNotUTF16() throws {
        let text = "😀 Él leyó «Cien años» ayer."
        var s = HighlightSelection(segments: [.init(chapterIndex: 0, blockIndex: 0, text: text)])
        s.confirmStart()
        s.step(1)
        let r = try XCTUnwrap(s.range)
        XCTAssertEqual(r.start.characterOffset, 2, "the emoji is one character, two UTF-16 units")
        XCTAssertEqual(r.end.characterOffset, 9)
    }

    // MARK: CFI

    func testCFIRangeRoundTrip() throws {
        let b = book([("Chapter One", "h1"),
                      ("Alice was beginning to get very tired.", "p"),
                      ("So she was considering in her own mind.", "p[2]"),
                      ("A quote.", "blockquote/p"),
                      ("Suddenly a White Rabbit ran close by her.", "p[3]")])
        let same = HighlightRange(pos(1, 6), pos(1, 19))
        XCTAssertEqual(HighlightCFI.cfi(for: same, in: b), "epubcfi(/6/4!/4/4,/1:6,/1:19)")
        XCTAssertEqual(HighlightCFI.range(fromCFI: "epubcfi(/6/4!/4/4,/1:6,/1:19)", in: b), same)

        let across = HighlightRange(pos(2, 3), pos(3, 5))
        let cfi = try XCTUnwrap(HighlightCFI.cfi(for: across, in: b))
        XCTAssertEqual(cfi, "epubcfi(/6/4!/4,/6/1:3,/8/2/1:5)")
        XCTAssertEqual(HighlightCFI.range(fromCFI: cfi, in: b), across)

        let toLast = HighlightRange(pos(0, 0), pos(4, 8))
        XCTAssertEqual(HighlightCFI.range(fromCFI: try XCTUnwrap(HighlightCFI.cfi(for: toLast, in: b)), in: b), toLast)

        // A highlight converts where it is in the book.
        let h = try XCTUnwrap(Highlight.make(from: pos(1, 6), to: pos(1, 19), in: b, chapterTitle: nil, createdAt: t0))
        XCTAssertEqual(HighlightCFI.cfi(for: h, in: b), "epubcfi(/6/4!/4/4,/1:6,/1:19)")
    }

    func testCFIFromReadest() {
        // Readest's own form: id assertions and offsets in UTF-16 units; a point CFI is not a range.
        let b = book([("Chapter One", "h1"), ("😀 Alice was beginning.", "p")])
        XCTAssertEqual(HighlightCFI.range(fromCFI: "epubcfi(/6/4[chap02]!/4[body]/4,/1:3,/1:8)", in: b),
                       HighlightRange(pos(1, 2), pos(1, 7)))
        XCTAssertNil(HighlightCFI.range(fromCFI: "epubcfi(/6/4!/4/4/1:3)", in: b))
        XCTAssertNil(HighlightCFI.range(fromCFI: "epubcfi(/6/4!/4/4,/1:3,/1:3)", in: b), "empty")
        XCTAssertNil(HighlightCFI.range(fromCFI: "garbage", in: b))
        XCTAssertNil(HighlightCFI.range(fromCFI: "epubcfi(/6/40!/4/4,/1:3,/1:8)", in: b), "a spine item past the book")
    }

    func testNoCFIAcrossSpineItems() {
        let b = ProcessedBook(metadata: alice.metadata, documentHash: "doc", metaHash: "",
                              chapters: [Chapter(spineIndex: 1, title: nil, blocks: [Block(text: "One.", xpointer: "/body/DocFragment[1]/body/p", globalOffset: 0)]),
                                         Chapter(spineIndex: 2, title: nil, blocks: [Block(text: "Two.", xpointer: "/body/DocFragment[2]/body/p", globalOffset: 4)])],
                              totalCharacters: 8)
        XCTAssertNil(HighlightCFI.cfi(for: HighlightRange(BookPosition(chapterIndex: 0, blockIndex: 0),
                                                          BookPosition(chapterIndex: 1, blockIndex: 0, characterOffset: 2)), in: b))
        XCTAssertEqual(HighlightCFI.cfi(for: HighlightRange(BookPosition(chapterIndex: 1, blockIndex: 0),
                                                            BookPosition(chapterIndex: 1, blockIndex: 0, characterOffset: 3)), in: b),
                       "epubcfi(/6/4!/4/2,/1:0,/1:3)")
    }

    // MARK: Colours

    /// The highlight tint keeps the text readable over it in every palette and still shows on the page.
    func testHighlightTintContrast() {
        typealias RGB = ThemePalette.RGB
        var palettes: [(String, ThemePalette)] = [("alwaysOn", .alwaysOn)]
        for theme in ReaderTypography.Theme.allCases {
            palettes.append(("\(theme)", theme.palette))
            palettes.append(("\(theme) increased", theme.increasedContrastPalette))
        }
        for (name, p) in palettes {
            XCTAssertGreaterThanOrEqual(p.highlightTextContrastRatio, 4.5, "\(name) text over highlight")
            XCTAssertGreaterThanOrEqual(p.highlightPageContrastRatio, 1.4, "\(name) highlight against the page")
            let secondaryMinimum = p == .alwaysOn ? 3.0 : 4.5
            XCTAssertGreaterThanOrEqual(RGB.contrast(p.secondaryText, p.highlight), secondaryMinimum, "\(name) quotes")
            XCTAssertGreaterThanOrEqual(RGB.contrast(p.accent, p.highlight), 4.5, "\(name) note markers")
        }
    }
}
