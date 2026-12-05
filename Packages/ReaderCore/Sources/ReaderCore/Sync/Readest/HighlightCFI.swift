import Foundation

/// Converts highlights to and from EPUB CFI ranges, the form Readest stores annotations in (#70, not synced yet).
///
/// A range CFI is `epubcfi(<parent>,<start>,<end>)`: the common parent path, then the rest of each end, e.g.
/// `epubcfi(/6/4!/4/10,/1:5,/1:20)` = characters 5 to 20 of the text of the 5th element child of `<body>` in the
/// 2nd spine item. Folito keeps only text blocks with XPointer paths of tag names and same-name indices, so the
/// element indices are counted, level by level, over the distinct child elements the chapter's blocks go through
/// (the inverse of `CFIResolver.position(for:in:)`, with the same approximation: exact when every sibling element
/// holds text). Offsets are UTF-16 code units into the block's first text node (`/1:n`), which is exact for a
/// block without inline markup before the point. A range across spine items has no CFI (nil).
public enum HighlightCFI {
    /// The CFI range of `range` in `book`; nil when an end is not in the book or the ends are in different
    /// spine items.
    public static func cfi(for range: HighlightRange, in book: ProcessedBook) -> String? {
        guard let range = range.clamped(in: book), !range.isEmpty,
              let a = point(range.start, in: book), let b = point(range.end, in: book),
              a.spine == b.spine else { return nil }
        // The common element path (the body step and the elements both ends go through).
        var common = 0
        while common < a.steps.count, common < b.steps.count, a.steps[common] == b.steps[common] { common += 1 }
        func path(_ steps: ArraySlice<Int>) -> String { steps.map { "/\($0)" }.joined() }
        let parent = "/6/\(a.spine * 2)!" + path(a.steps[..<common])
        let start = path(a.steps[common...]) + "/1:\(a.offset)"
        let end = path(b.steps[common...]) + "/1:\(b.offset)"
        return "epubcfi(\(parent),\(start),\(end))"
    }

    /// The CFI range of `highlight` where it is in `book` (`Highlight.resolvedRange(in:)`).
    public static func cfi(for highlight: Highlight, in book: ProcessedBook) -> String? {
        highlight.resolvedRange(in: book).flatMap { cfi(for: $0, in: book) }
    }

    /// The passage a range CFI (`epubcfi(parent,start,end)`) covers in `book`; nil for anything else or a
    /// passage that cannot be placed.
    public static func range(fromCFI raw: String, in book: ProcessedBook) -> HighlightRange? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("epubcfi(") {
            guard s.hasSuffix(")") else { return nil }
            s = String(s.dropFirst("epubcfi(".count).dropLast())
        }
        guard let plain = EPUBCFI.removingAssertions(s) else { return nil }
        let parts = plain.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let a = position(parts[0] + parts[1], in: book),
              let b = position(parts[0] + parts[2], in: book) else { return nil }
        let range = HighlightRange(a, b)
        return range.isEmpty ? nil : range
    }

    /// A point CFI (no range) placed in `book`: its block, and the character offset of a trailing `:n` on a
    /// text step (0 otherwise).
    static func position(_ cfi: String, in book: ProcessedBook) -> BookPosition? {
        guard let parsed = EPUBCFI(cfi), var p = CFIResolver.position(for: parsed, in: book),
              book.chapters.indices.contains(p.chapterIndex),
              book.chapters[p.chapterIndex].blocks.indices.contains(p.blockIndex) else { return nil }
        let text = book.chapters[p.chapterIndex].blocks[p.blockIndex].text
        if let colon = cfi.lastIndex(of: ":") {
            let steps = cfi[..<colon]
            let lastStep = steps.split(separator: "/").last.flatMap { Int($0) }
            let digits = cfi[cfi.index(after: colon)...].prefix { $0.isNumber }
            if let lastStep, lastStep % 2 == 1, let n = Int(digits) {
                p.characterOffset = HighlightSelection.characterOffset(utf16: n, in: text)
            }
        }
        return p
    }

    /// The steps of `position` below the spine item: `<body>` (4), the element children, and the UTF-16 offset.
    static func point(_ position: BookPosition, in book: ProcessedBook) -> (spine: Int, steps: [Int], offset: Int)? {
        let chapter = book.chapters[position.chapterIndex]
        let paths: [[PathStep]] = chapter.blocks.map { ParsedXPointer.parse($0.xpointer)?.steps ?? [] }
        let target = paths[position.blockIndex]
        var candidates = Array(paths.indices)
        var steps = [4]
        for depth in target.indices {
            let deeper = candidates.filter { paths[$0].count > depth }
            var children: [PathStep] = []
            for i in deeper where !children.contains(paths[i][depth]) { children.append(paths[i][depth]) }
            guard let k = children.firstIndex(of: target[depth]) else { return nil }
            steps.append((k + 1) * 2)
            candidates = deeper.filter { paths[$0][depth] == target[depth] }
        }
        let text = chapter.blocks[position.blockIndex].text
        let offset = min(max(position.characterOffset, 0), text.count)
        let utf16 = text.index(text.startIndex, offsetBy: offset).utf16Offset(in: text)
        return (max(chapter.spineIndex, 1), steps, utf16)
    }
}
