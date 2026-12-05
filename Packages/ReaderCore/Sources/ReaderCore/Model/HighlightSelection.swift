import Foundation

/// Choosing a passage word by word (#165): the watch's highlight picker turns the Digital Crown into a cursor
/// over the words of a few paragraphs (the one at the reading line and the ones after it in the chapter), first
/// to the start word, then to the end word. Pure, so it is tested here; the watch only draws it.
public struct HighlightSelection: Equatable, Sendable {
    /// One paragraph the cursor can move through.
    public struct Segment: Equatable, Sendable {
        public var chapterIndex: Int
        public var blockIndex: Int
        public var text: String

        public init(chapterIndex: Int, blockIndex: Int, text: String) {
            self.chapterIndex = chapterIndex
            self.blockIndex = blockIndex
            self.text = text
        }
    }

    /// A word of a segment (its `WordToken` ranges are UTF-16, into the segment's text).
    public struct Word: Equatable, Sendable {
        public var segment: Int
        public var token: WordToken
    }

    public enum Phase: Equatable, Sendable {
        /// Choosing the first word.
        case start
        /// The first word is set; choosing the last one.
        case end
    }

    /// A piece of the text around the cursor, for drawing the selection as it grows.
    public struct Run: Equatable, Sendable {
        public var text: String
        public var isSelected: Bool
        public var isCursor: Bool
    }

    /// The words around the cursor, in the cursor's paragraph.
    public struct Context: Equatable, Sendable {
        public var runs: [Run]
        public var hasMoreBefore: Bool
        public var hasMoreAfter: Bool
    }

    public let segments: [Segment]
    public let words: [Word]
    public private(set) var phase: Phase = .start
    /// The first word, once set (`confirmStart`).
    public private(set) var anchor: Int?
    /// The word under the cursor.
    public private(set) var cursor: Int = 0

    /// - Parameter startCharacterOffset: character offset in the first segment of the word to start on (the
    ///   reading line); nil starts on the first word.
    public init(segments: [Segment], language: String? = nil, startCharacterOffset: Int? = nil) {
        self.segments = segments
        var words: [Word] = []
        for (i, s) in segments.enumerated() {
            words += WordTokenizer.tokens(in: s.text, language: language).map { Word(segment: i, token: $0) }
        }
        self.words = words
        if let offset = startCharacterOffset, let first = segments.first {
            let tokens = words.filter { $0.segment == 0 }.map(\.token)
            if !tokens.isEmpty {
                cursor = TapPosition.tokenIndex(forCharacterOffset: offset, in: first.text, tokens: tokens)
            }
        }
    }

    /// The paragraphs a selection starting at `position` may cover: that block and the text blocks after it in its
    /// chapter, at most `maxBlocks` of them (pictures are skipped). Empty when the position is not in the book.
    public static func segments(in book: ProcessedBook, from position: BookPosition, maxBlocks: Int = 8) -> [Segment] {
        guard book.chapters.indices.contains(position.chapterIndex) else { return [] }
        let blocks = book.chapters[position.chapterIndex].blocks
        guard blocks.indices.contains(position.blockIndex) else { return [] }
        var out: [Segment] = []
        for bi in position.blockIndex..<blocks.count where out.count < maxBlocks {
            let block = blocks[bi]
            guard !block.isImage, !block.text.isEmpty else { continue }
            out.append(Segment(chapterIndex: position.chapterIndex, blockIndex: bi, text: block.text))
        }
        return out
    }

    public var hasWords: Bool { !words.isEmpty }
    public var currentWord: String { words.indices.contains(cursor) ? words[cursor].token.text : "" }

    /// The selected words: the cursor alone while choosing the start, then from the start word to the cursor
    /// (in either direction).
    public var selectedWords: ClosedRange<Int> {
        guard let anchor else { return cursor...cursor }
        return min(anchor, cursor)...max(anchor, cursor)
    }

    public var selectedWordCount: Int { hasWords ? selectedWords.count : 0 }

    public var canStepBack: Bool { hasWords && cursor > 0 }
    public var canStepForward: Bool { hasWords && cursor < words.count - 1 }

    /// Puts the cursor on word `index` (clamped). Returns whether it moved.
    @discardableResult
    public mutating func setCursor(_ index: Int) -> Bool {
        guard hasWords else { return false }
        let target = min(max(index, 0), words.count - 1)
        guard target != cursor else { return false }
        cursor = target
        return true
    }

    /// Moves the cursor by `delta` words. Returns whether it moved.
    @discardableResult
    public mutating func step(_ delta: Int) -> Bool { setCursor(cursor + delta) }

    /// The word under the cursor becomes the start; the cursor now picks the end.
    public mutating func confirmStart() {
        guard hasWords else { return }
        anchor = cursor
        phase = .end
    }

    /// Back to choosing the start, on the start word chosen before.
    public mutating func backToStart() {
        if let anchor { cursor = anchor }
        anchor = nil
        phase = .start
    }

    /// The selected passage: from the start of the first selected word to the end of the last one.
    public var range: HighlightRange? {
        guard hasWords else { return nil }
        let first = words[selectedWords.lowerBound], last = words[selectedWords.upperBound]
        let a = segments[first.segment], b = segments[last.segment]
        let start = BookPosition(chapterIndex: a.chapterIndex, blockIndex: a.blockIndex,
                                 characterOffset: Self.characterOffset(utf16: first.token.range.location, in: a.text))
        let end = BookPosition(chapterIndex: b.chapterIndex, blockIndex: b.blockIndex,
                               characterOffset: Self.characterOffset(utf16: NSMaxRange(last.token.range), in: b.text))
        let range = HighlightRange(start, end)
        return range.isEmpty ? nil : range
    }

    /// `radius` words on each side of the cursor, in its paragraph, cut into runs: selected or not, and the cursor
    /// word on its own. Text between two selected words is selected too.
    public func context(radius: Int = 4) -> Context? {
        guard words.indices.contains(cursor) else { return nil }
        let segment = words[cursor].segment
        let inSegment = words.indices.filter { words[$0].segment == segment }
        guard let pos = inSegment.firstIndex(of: cursor) else { return nil }
        let firstPos = max(0, pos - radius), lastPos = min(inSegment.count - 1, pos + radius)
        let text = segments[segment].text
        let selected = selectedWords
        var runs: [Run] = []
        func append(_ s: String, selected: Bool, cursor: Bool) {
            guard !s.isEmpty else { return }
            if let last = runs.last, last.isSelected == selected, !last.isCursor, !cursor {
                runs[runs.count - 1].text += s
            } else {
                runs.append(Run(text: s, isSelected: selected, isCursor: cursor))
            }
        }
        for p in firstPos...lastPos {
            let w = inSegment[p]
            if p > firstPos {
                let prev = inSegment[p - 1]
                let gap = Self.slice(text, from: NSMaxRange(words[prev].token.range), to: words[w].token.range.location)
                append(gap, selected: selected.contains(prev) && selected.contains(w), cursor: false)
            }
            let r = words[w].token.range
            append(Self.slice(text, from: r.location, to: NSMaxRange(r)), selected: selected.contains(w), cursor: w == cursor)
        }
        return Context(runs: runs, hasMoreBefore: firstPos > 0 || segment > 0,
                       hasMoreAfter: lastPos < inSegment.count - 1 || segment < segments.count - 1)
    }

    /// Character offset (Swift `Character`s, like `BookPosition.characterOffset`) of a UTF-16 offset in `text`.
    public static func characterOffset(utf16: Int, in text: String) -> Int {
        let clamped = min(max(utf16, 0), text.utf16.count)
        guard let index = String.Index(utf16Offset: clamped, in: text).samePosition(in: text) else {
            // Inside a character (a stale range): count the characters before it.
            let idx = text.utf16.index(text.utf16.startIndex, offsetBy: clamped)
            return text[..<idx].count
        }
        return text.distance(from: text.startIndex, to: index)
    }

    private static func slice(_ text: String, from: Int, to: Int) -> String {
        let utf16 = text.utf16
        guard from < to, let lo = utf16.index(utf16.startIndex, offsetBy: from, limitedBy: utf16.endIndex),
              let hi = utf16.index(utf16.startIndex, offsetBy: to, limitedBy: utf16.endIndex) else { return "" }
        return String(text[lo..<hi])
    }
}
