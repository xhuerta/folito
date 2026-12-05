import Foundation

/// A span of a book between two positions, normalized so `start <= end`. `start` is the first character and
/// `end` the position just past the last one (exclusive), both in the `BookPosition` form the reader uses
/// (chapter, block, character offset in the block's text).
public struct HighlightRange: Equatable, Sendable {
    public private(set) var start: BookPosition
    public private(set) var end: BookPosition

    /// The span between `a` and `b`, in whichever order they come (a selection may be made backwards).
    public init(_ a: BookPosition, _ b: BookPosition) {
        if b < a {
            start = b
            end = a
        } else {
            start = a
            end = b
        }
    }

    /// Nothing selected: both ends are the same position.
    public var isEmpty: Bool { start == end }

    /// Whether the span reaches into the block at (`chapterIndex`, `blockIndex`), even by zero characters at an end.
    public func touches(chapterIndex: Int, blockIndex: Int) -> Bool {
        let block = (chapterIndex, blockIndex)
        return !(block < (start.chapterIndex, start.blockIndex)) && !((end.chapterIndex, end.blockIndex) < block)
    }

    /// The characters of the block at (`chapterIndex`, `blockIndex`) that the span covers, as character offsets
    /// into the block's text of `textLength` characters; nil when it covers none of them.
    public func characterRange(chapterIndex: Int, blockIndex: Int, textLength: Int) -> Range<Int>? {
        guard touches(chapterIndex: chapterIndex, blockIndex: blockIndex), textLength > 0 else { return nil }
        let isStartBlock = start.chapterIndex == chapterIndex && start.blockIndex == blockIndex
        let isEndBlock = end.chapterIndex == chapterIndex && end.blockIndex == blockIndex
        let lower = isStartBlock ? min(max(start.characterOffset, 0), textLength) : 0
        let upper = isEndBlock ? min(max(end.characterOffset, 0), textLength) : textLength
        return lower < upper ? lower..<upper : nil
    }

    /// Whether the span covers at least one character of the block.
    public func intersects(chapterIndex: Int, blockIndex: Int, textLength: Int) -> Bool {
        characterRange(chapterIndex: chapterIndex, blockIndex: blockIndex, textLength: textLength) != nil
    }

    /// Whether the span covers at least one character of `characters` (character offsets, e.g. a word) in the
    /// block at (`chapterIndex`, `blockIndex`).
    public func intersects(_ characters: Range<Int>, chapterIndex: Int, blockIndex: Int, textLength: Int) -> Bool {
        guard let covered = characterRange(chapterIndex: chapterIndex, blockIndex: blockIndex, textLength: textLength)
        else { return false }
        return covered.overlaps(characters)
    }

    /// Whether the span covers the whole of a block of `textLength` characters.
    public func covers(chapterIndex: Int, blockIndex: Int, textLength: Int) -> Bool {
        characterRange(chapterIndex: chapterIndex, blockIndex: blockIndex, textLength: textLength) == 0..<textLength
    }

    /// The span with both ends inside `book` (offsets clamped to their block's text); nil when an end's block is
    /// not in the book.
    public func clamped(in book: ProcessedBook) -> HighlightRange? {
        guard let a = Self.clamp(start, in: book), let b = Self.clamp(end, in: book) else { return nil }
        return HighlightRange(a, b)
    }

    /// The span cut at spine item (EPUB file) boundaries: one range per spine item it covers, in book order, each
    /// with at least one character. A Readest note (and an EPUB CFI range) cannot leave its spine item, so a
    /// highlight that runs into the next chapter's file becomes one note per file (#70). Empty when an end is not
    /// in the book.
    public func splitBySpineItem(in book: ProcessedBook) -> [HighlightRange] {
        guard let range = clamped(in: book), !range.isEmpty else { return [] }
        // Runs of consecutive chapters in the same spine item.
        var groups: [ClosedRange<Int>] = []
        for ci in range.start.chapterIndex...range.end.chapterIndex {
            if let last = groups.last, book.chapters[last.upperBound].spineIndex == book.chapters[ci].spineIndex {
                groups[groups.count - 1] = last.lowerBound...ci
            } else {
                groups.append(ci...ci)
            }
        }
        var pieces: [HighlightRange] = []
        for group in groups {
            let withBlocks = group.filter { !book.chapters[$0].blocks.isEmpty }
            guard let first = withBlocks.first, let last = withBlocks.last else { continue }
            let lower = group.contains(range.start.chapterIndex) ? range.start
                : BookPosition(chapterIndex: first, blockIndex: 0)
            let lastBlocks = book.chapters[last].blocks
            let upper = group.contains(range.end.chapterIndex) ? range.end
                : BookPosition(chapterIndex: last, blockIndex: lastBlocks.count - 1,
                               characterOffset: lastBlocks[lastBlocks.count - 1].text.count)
            let piece = HighlightRange(lower, upper)
            if !piece.isEmpty, !Highlight.text(of: piece, in: book).isEmpty { pieces.append(piece) }
        }
        return pieces
    }

    static func clamp(_ position: BookPosition, in book: ProcessedBook) -> BookPosition? {
        guard book.chapters.indices.contains(position.chapterIndex) else { return nil }
        let blocks = book.chapters[position.chapterIndex].blocks
        guard blocks.indices.contains(position.blockIndex) else { return nil }
        var p = position
        p.characterOffset = min(max(p.characterOffset, 0), blocks[p.blockIndex].text.count)
        return p
    }
}

/// A passage the reader chose to keep (#165), kept per book on the watch and mirrored on the iPhone
/// (`HighlightStore`, `HighlightsWire`).
///
/// Like a `Bookmark`, each end keeps the `BookPosition` it was made at and its XPointer: a book the iPhone sends
/// again (same document hash) may be processed into different blocks, and the XPointers still find the passage
/// (`resolvedRange(in:)`). The range converts to an EPUB CFI range (`HighlightCFI`) for Readest annotations (#70).
/// `createdAt` / `updatedAt` and the `isDeleted` tombstone let two copies be merged by timestamp (`HighlightList.merge`).
public struct Highlight: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// The book (`ProcessedBook.documentHash`).
    public var documentHash: String
    /// First character of the passage.
    public var start: BookPosition
    /// Just past the last character of the passage (exclusive).
    public var end: BookPosition
    /// XPointers of `start` / `end` (with the in-block offset), as the sync services use them; nil when unknown.
    public var startXPointer: String?
    public var endXPointer: String?
    /// The passage itself (paragraphs separated by "\n"), at most `maxTextLength` characters.
    public var text: String
    /// Title of the chapter the passage starts in (nil in untitled front matter).
    public var chapterTitle: String?
    /// 0...1 of the whole book at `start`.
    public var percentage: Double
    public var createdAt: Date
    /// Last change (made, or deleted). The newer copy wins a merge.
    public var updatedAt: Date
    /// Deleted: kept as a tombstone so the deletion reaches the other device (and, later, the sync service).
    public var isDeleted: Bool

    /// The longest passage kept, in characters (a long selection is cut there and ends with "…").
    public static let maxTextLength = 2000
    /// Length of `snippet`, in characters.
    public static let snippetLength = 80

    public init(id: UUID = UUID(), documentHash: String, start: BookPosition, end: BookPosition,
                startXPointer: String? = nil, endXPointer: String? = nil, text: String, chapterTitle: String?,
                percentage: Double, createdAt: Date, updatedAt: Date? = nil, isDeleted: Bool = false) {
        let range = HighlightRange(start, end)
        self.id = id
        self.documentHash = documentHash
        self.start = range.start
        self.end = range.end
        // The XPointers follow their positions when the ends were given backwards.
        let swapped = end < start
        self.startXPointer = swapped ? endXPointer : startXPointer
        self.endXPointer = swapped ? startXPointer : endXPointer
        self.text = text
        self.chapterTitle = Self.cleanTitle(chapterTitle)
        self.percentage = Self.clampedFraction(percentage)
        self.createdAt = createdAt
        self.updatedAt = max(updatedAt ?? createdAt, createdAt)
        self.isDeleted = isDeleted
    }

    /// The passage's span.
    public var range: HighlightRange { HighlightRange(start, end) }

    /// The first words of the passage for a list row (whitespace collapsed, cut after a whole word, "…").
    public var snippet: String { Bookmark.snippet(from: text, at: 0, maxLength: Self.snippetLength) }

    enum CodingKeys: String, CodingKey {
        case id, documentHash, start, end, startXPointer, endXPointer, text, chapterTitle, percentage, createdAt,
             updatedAt, deleted
    }

    /// Lenient: only the id and the two ends are required, so a later version can add or drop other fields.
    /// Ends stored backwards are put in order.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSinceReferenceDate: 0)
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  documentHash: try c.decodeIfPresent(String.self, forKey: .documentHash) ?? "",
                  start: try c.decode(BookPosition.self, forKey: .start),
                  end: try c.decode(BookPosition.self, forKey: .end),
                  startXPointer: try c.decodeIfPresent(String.self, forKey: .startXPointer),
                  endXPointer: try c.decodeIfPresent(String.self, forKey: .endXPointer),
                  text: try c.decodeIfPresent(String.self, forKey: .text) ?? "",
                  chapterTitle: try c.decodeIfPresent(String.self, forKey: .chapterTitle),
                  percentage: try c.decodeIfPresent(Double.self, forKey: .percentage) ?? 0,
                  createdAt: createdAt,
                  updatedAt: try c.decodeIfPresent(Date.self, forKey: .updatedAt),
                  isDeleted: try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(documentHash, forKey: .documentHash)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encodeIfPresent(startXPointer, forKey: .startXPointer)
        try c.encodeIfPresent(endXPointer, forKey: .endXPointer)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(chapterTitle, forKey: .chapterTitle)
        try c.encode(percentage, forKey: .percentage)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        if isDeleted { try c.encode(true, forKey: .deleted) }
    }

    /// A highlight of the passage between `a` and `b` (in either order) in `book`: its text, XPointers and
    /// percentage come from the book. Nil when an end is not in the book or the passage has no text.
    public static func make(from a: BookPosition, to b: BookPosition, in book: ProcessedBook, chapterTitle: String?,
                            createdAt: Date, id: UUID = UUID()) -> Highlight? {
        guard let range = HighlightRange(a, b).clamped(in: book), !range.isEmpty else { return nil }
        let text = Self.text(of: range, in: book)
        guard !text.isEmpty else { return nil }
        let resolver = XPointerResolver()
        let start = resolver.locate(range.start, in: book)
        let end = resolver.locate(range.end, in: book)
        return Highlight(id: id, documentHash: book.documentHash, start: range.start, end: range.end,
                         startXPointer: start?.xpointer, endXPointer: end?.xpointer, text: text,
                         chapterTitle: chapterTitle, percentage: start?.percentage ?? 0, createdAt: createdAt)
    }

    /// The text `range` covers in `book`: each block's part, trimmed, paragraphs joined with "\n" (pictures
    /// have no text and are skipped), cut at `maxTextLength` characters.
    public static func text(of range: HighlightRange, in book: ProcessedBook) -> String {
        var parts: [String] = []
        var length = 0
        var ci = range.start.chapterIndex
        var bi = range.start.blockIndex
        while ci < book.chapters.count, length <= maxTextLength {
            let blocks = book.chapters[ci].blocks
            if bi >= blocks.count {
                ci += 1
                bi = 0
                continue
            }
            if (range.end.chapterIndex, range.end.blockIndex) < (ci, bi) { break }
            let text = blocks[bi].text
            if let r = range.characterRange(chapterIndex: ci, blockIndex: bi, textLength: text.count) {
                let lo = text.index(text.startIndex, offsetBy: r.lowerBound)
                let hi = text.index(text.startIndex, offsetBy: r.upperBound)
                let part = text[lo..<hi].trimmingCharacters(in: .whitespacesAndNewlines)
                if !part.isEmpty {
                    parts.append(part)
                    length += part.count + 1
                }
            }
            bi += 1
        }
        let joined = parts.joined(separator: "\n")
        guard joined.count > maxTextLength else { return joined }
        return String(joined.prefix(maxTextLength)) + "…"
    }

    /// Where the passage is in `book`: both XPointers resolved to the same elements (so a re-sent, re-processed
    /// copy of the book still shows the passage), else the stored positions if the book still has those blocks.
    /// Nil when neither fits (or the span would be empty): jump to `percentage` then.
    public func resolvedRange(in book: ProcessedBook,
                              resolver: XPointerResolving = XPointerResolver()) -> HighlightRange? {
        func resolve(_ xpointer: String?) -> BookPosition? {
            guard let xpointer, !xpointer.isEmpty,
                  case .position(let found, let trimmed)? = resolver.resolve(xpointer, percentage: nil, in: book),
                  trimmed == 0 else { return nil }
            return found
        }
        if let a = resolve(startXPointer), let b = resolve(endXPointer) {
            let found = HighlightRange(a, b)
            if !found.isEmpty { return found }
        }
        guard let stored = range.clamped(in: book), !stored.isEmpty else { return nil }
        return stored
    }

    private static func clampedFraction(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    private static func cleanTitle(_ title: String?) -> String? {
        guard let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

/// The highlights of one book: the visible ones newest first (`items`) and the deleted ones kept as tombstones
/// (`all`), one entry per id.
public struct HighlightList: Codable, Sendable, Equatable {
    public static let formatVersion = 1

    /// Every entry, tombstones included, newest first.
    public private(set) var all: [Highlight]

    public init(_ highlights: [Highlight] = []) {
        var byID: [UUID: Highlight] = [:]
        for h in highlights {
            if let kept = byID[h.id], !Self.wins(h, over: kept) { continue }
            byID[h.id] = h
        }
        all = byID.values.sorted(by: Self.newestFirst)
    }

    /// The highlights that are not deleted, newest first.
    public var items: [Highlight] { all.filter { !$0.isDeleted } }
    public var isEmpty: Bool { !all.contains { !$0.isDeleted } }
    public var count: Int { all.reduce(0) { $0 + ($1.isDeleted ? 0 : 1) } }

    /// What `add` did.
    public enum AddResult: Equatable, Sendable {
        case added(Highlight)
        /// The same passage is highlighted already (returned); nothing changed.
        case duplicate(Highlight)
    }

    public func highlight(id: UUID) -> Highlight? { all.first { $0.id == id } }

    /// Adds `highlight` unless a visible one covers exactly the same passage.
    @discardableResult
    public mutating func add(_ highlight: Highlight) -> AddResult {
        if let existing = items.first(where: { $0.start == highlight.start && $0.end == highlight.end }) {
            return .duplicate(existing)
        }
        all.removeAll { $0.id == highlight.id }
        all.append(highlight)
        all.sort(by: Self.newestFirst)
        return .added(highlight)
    }

    /// Deletes the highlight with `id` (it stays as a tombstone stamped `date`); false when there is no visible one.
    @discardableResult
    public mutating func remove(id: UUID, at date: Date) -> Bool {
        guard let i = all.firstIndex(where: { $0.id == id && !$0.isDeleted }) else { return false }
        all[i].isDeleted = true
        // Strictly newer than the copy the other device has, even with a clock a little behind.
        all[i].updatedAt = max(date, all[i].updatedAt.addingTimeInterval(0.001))
        return true
    }

    /// Deletes the highlights at `offsets` of `items` (a list's swipe to delete); other offsets are ignored.
    public mutating func remove(atOffsets offsets: IndexSet, at date: Date) {
        let visible = items
        for id in offsets.filter({ visible.indices.contains($0) }).map({ visible[$0].id }) {
            remove(id: id, at: date)
        }
    }

    /// The visible highlights that cover at least one character of the block at (`chapterIndex`, `blockIndex`),
    /// using their stored positions.
    public func highlights(inChapter chapterIndex: Int, block blockIndex: Int, textLength: Int) -> [Highlight] {
        items.filter { $0.range.intersects(chapterIndex: chapterIndex, blockIndex: blockIndex, textLength: textLength) }
    }

    /// Takes `incoming` (the other device's copy) into this list: per id, the copy with the newer `updatedAt`
    /// wins; on a tie a deletion wins, then the local copy. Returns whether anything changed.
    @discardableResult
    public mutating func merge(_ incoming: HighlightList) -> Bool {
        var byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        var changed = false
        for h in incoming.all {
            if let local = byID[h.id], !Self.wins(h, over: local) { continue }
            if byID[h.id] == h { continue }
            byID[h.id] = h
            changed = true
        }
        if changed { all = byID.values.sorted(by: Self.newestFirst) }
        return changed
    }

    /// Puts `highlight` in place of the entry with its id (or adds it), whatever its passage. Used by the Readest
    /// merge, which decides itself which copy wins.
    public mutating func replace(_ highlight: Highlight) {
        all.removeAll { $0.id == highlight.id }
        all.append(highlight)
        all.sort(by: Self.newestFirst)
    }

    /// Whether `a` replaces `b` (same id) in a merge.
    static func wins(_ a: Highlight, over b: Highlight) -> Bool {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
        return a.isDeleted && !b.isDeleted
    }

    /// Newest first; equal dates (same clock tick) further into the book first, then by id, so the order is stable.
    static func newestFirst(_ a: Highlight, _ b: Highlight) -> Bool {
        if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
        if a.start != b.start { return b.start < a.start }
        return a.id.uuidString < b.id.uuidString
    }

    // MARK: Coding

    enum CodingKeys: String, CodingKey { case version, highlights }

    /// A highlight that fails to decode is skipped; the others are kept.
    private struct LossyHighlight: Decodable {
        let value: Highlight?
        init(from decoder: Decoder) throws { value = try? Highlight(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let lossy = try c.decodeIfPresent([LossyHighlight].self, forKey: .highlights) ?? []
        self.init(lossy.compactMap(\.value))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.formatVersion, forKey: .version)
        try c.encode(all, forKey: .highlights)
    }
}

/// Highlights per book (keyed by document hash) in `UserDefaults`: on the watch next to the reading positions and
/// bookmarks, on the iPhone in its own defaults. A book the iPhone sends again keeps its document hash and so its
/// highlights; deleting the book on the watch removes them there.
public final class HighlightStore: @unchecked Sendable {
    public static let key = "reading.highlights"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Every book's highlights (tombstones included), keyed by document hash.
    public func all() -> [String: HighlightList] {
        guard let data = defaults.data(forKey: Self.key),
              let map = try? JSONDecoder().decode([String: HighlightList].self, from: data) else { return [:] }
        return map
    }

    public func load(documentHash: String) -> HighlightList {
        all()[documentHash] ?? HighlightList()
    }

    /// Saves `list` for the book; a list without any entry (not even a tombstone) removes the book's entry.
    public func save(_ list: HighlightList, documentHash: String) {
        var map = all()
        map[documentHash] = list.all.isEmpty ? nil : list
        write(map)
    }

    @discardableResult
    public func add(_ highlight: Highlight, documentHash: String) -> HighlightList.AddResult {
        var list = load(documentHash: documentHash)
        let result = list.add(highlight)
        if case .added = result { save(list, documentHash: documentHash) }
        return result
    }

    /// Deletes one highlight (a tombstone) and returns the book's list.
    @discardableResult
    public func remove(id: UUID, documentHash: String, at date: Date) -> HighlightList {
        var list = load(documentHash: documentHash)
        if list.remove(id: id, at: date) { save(list, documentHash: documentHash) }
        return list
    }

    /// Merges the other device's copy of a book's highlights; returns the merged list when something changed.
    @discardableResult
    public func merge(_ incoming: HighlightList, documentHash: String) -> HighlightList? {
        var list = load(documentHash: documentHash)
        guard list.merge(incoming) else { return nil }
        save(list, documentHash: documentHash)
        return list
    }

    /// Removes every highlight of one book (the book was deleted).
    public func remove(documentHash: String) {
        var map = all()
        guard map.removeValue(forKey: documentHash) != nil else { return }
        write(map)
    }

    /// Removes the highlights of every book (Reset).
    public func removeAll() { defaults.removeObject(forKey: Self.key) }

    private func write(_ map: [String: HighlightList]) {
        if map.isEmpty { defaults.removeObject(forKey: Self.key); return }
        if let data = try? JSONEncoder().encode(map) { defaults.set(data, forKey: Self.key) }
    }
}

/// The highlights of one book as a WatchConnectivity message (docs/WATCH_CONNECTIVITY.md, "Highlights"), both
/// directions with `transferUserInfo`: `{ type: "highlights", documentHash, highlights: <JSON string of the
/// book's HighlightList, tombstones included> }`. The receiver merges it (`HighlightList.merge`).
public enum HighlightsWire {
    public static let type = "highlights"
    public static let typeKey = "type"
    public static let documentHashKey = "documentHash"
    public static let highlightsKey = "highlights"

    public static func message(documentHash: String, list: HighlightList) -> [String: Any] {
        let json = (try? JSONEncoder().encode(list)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return [typeKey: type, documentHashKey: documentHash, highlightsKey: json]
    }

    /// The book and its highlights in a `highlights` message; nil for any other message or an unreadable one.
    /// Entries that name another book are dropped; entries without a book take the message's.
    public static func decode(from info: [String: Any]) -> (documentHash: String, list: HighlightList)? {
        guard (info[typeKey] as? String) == type,
              let hash = info[documentHashKey] as? String, !hash.isEmpty,
              let json = info[highlightsKey] as? String,
              let list = try? JSONDecoder().decode(HighlightList.self, from: Data(json.utf8)) else { return nil }
        let kept = list.all.compactMap { h -> Highlight? in
            if h.documentHash == hash { return h }
            guard h.documentHash.isEmpty else { return nil }
            var copy = h
            copy.documentHash = hash
            return copy
        }
        return (hash, HighlightList(kept))
    }
}
