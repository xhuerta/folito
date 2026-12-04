import Foundation

/// TXT and TXTZ (#162). The text is decoded (`TextEncodingDetector`), cut into paragraphs (`PlainTextLayout`)
/// and into chapters at the headings it finds; without headings a long text is cut into chapters by size.
///
/// Positions: chapter N is `DocFragment[N]`, and each block's XPointer names its element (`p`, `h1`, `h2`, `h3`)
/// by its index in the chapter. KOReader lays out a TXT file differently, so KOSync positions of TXT books are
/// only as good as the percentage; Folito's own positions (watch, iPhone) are exact.
public struct PlainTextImporter: BookFormatImporter {
    public let formats: Set<BookFormat> = [.txt, .txtz]
    /// Larger texts are refused (`BookImportError.fileTooLarge`): a novel is a few MB.
    public static let maxTextBytes = 32 * 1024 * 1024

    private let identity: DocumentIdentifying
    private let xpointers: XPointerGenerating

    public init(identity: DocumentIdentifying = DocumentIdentity(), xpointers: XPointerGenerating = XPointerGenerator()) {
        self.identity = identity
        self.xpointers = xpointers
    }

    public func importBook(at url: URL, format: BookFormat, fileName: String) throws -> ImportedBook {
        let fallbackTitle = BookImporter.title(fromFileName: fileName) ?? ""
        let data: Data
        var opf: (details: EPUBDetails, metadata: BookMetadata, cover: EPUBCover?)?
        if format == .txtz {
            (data, opf) = try Self.readTXTZ(at: url, fallbackTitle: fallbackTitle)
        } else {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            guard size <= Self.maxTextBytes else { throw BookImportError.fileTooLarge }
            do { data = try Data(contentsOf: url) } catch { throw EPUBError.invalidArchive }
        }
        guard !data.isEmpty else { throw BookImportError.emptyFile }
        let decoded = TextEncodingDetector.decode(data)
        guard TextEncodingDetector.looksLikeText(decoded.text) else { throw BookImportError.unrecognizedFormat }

        let structure = PlainTextLayout.structure(decoded.text)
        guard !structure.chapters.isEmpty else { throw BookImportError.noText }

        var metadata: BookMetadata
        if let opf {
            metadata = opf.metadata
        } else {
            let header = PlainTextLayout.gutenbergHeader(decoded.text)
            metadata = BookMetadata(title: header.title ?? fallbackTitle, authors: header.author.map { [$0] } ?? [],
                                    language: nil)
        }
        if metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { metadata.title = fallbackTitle }

        let built = build(structure)
        let book = ProcessedBook(metadata: metadata, documentHash: try identity.partialMD5(fileAt: url),
                                 metaHash: identity.metaHash(for: metadata), chapters: built.chapters,
                                 totalCharacters: built.totalCharacters, toc: built.toc,
                                 tocSource: built.toc == nil ? nil : .headings)
        var details = opf?.details
        if details != nil, details?.title.isEmpty == true { details?.title = metadata.title }
        return ImportedBook(book: book, format: format, details: details, cover: opf?.cover)
    }

    // MARK: - Blocks

    func build(_ structure: PlainTextLayout.Structure) -> (chapters: [Chapter], totalCharacters: Int, toc: [TOCEntry]?) {
        var chapters: [Chapter] = []
        var toc: [TOCEntry] = []
        var offset = 0
        let topLevel = structure.chapters.compactMap { $0.heading?.level }.min() ?? 1
        var previousDepth = -1
        for (ci, chapter) in structure.chapters.enumerated() {
            let spineIndex = ci + 1
            var counts: [String: Int] = [:]
            var blocks: [Block] = []
            for paragraph in chapter.paragraphs {
                let element: String
                switch paragraph.style {
                case .heading1: element = "h1"
                case .heading2: element = "h2"
                case .heading3: element = "h3"
                default: element = "p"
                }
                let index = (counts[element] ?? 0) + 1
                counts[element] = index
                blocks.append(Block(text: paragraph.text, style: paragraph.style,
                                    xpointer: xpointers.xpointer(spineIndex: spineIndex,
                                                                 path: [PathStep(name: element, index: index)],
                                                                 textOffset: 0),
                                    globalOffset: offset))
                offset += paragraph.text.count
            }
            chapters.append(Chapter(spineIndex: spineIndex, title: chapter.title, blocks: blocks))
            if let heading = chapter.heading, let title = chapter.title {
                let depth = min(max(heading.level - topLevel, 0), previousDepth + 1)
                toc.append(TOCEntry(title: TOCBuilder.label(title), depth: depth,
                                    position: BookPosition(chapterIndex: ci, blockIndex: 0)))
                previousDepth = depth
            }
        }
        return (chapters, offset, toc.isEmpty ? nil : toc)
    }

    // MARK: - TXTZ

    /// The text entry of a TXTZ (`index.txt`, else the largest `.txt`) and its `metadata.opf`, when there is one.
    static func readTXTZ(at url: URL, fallbackTitle: String) throws
        -> (Data, (details: EPUBDetails, metadata: BookMetadata, cover: EPUBCover?)?) {
        let zip: ZipReader
        do { zip = try ZipReader(url: url) } catch { throw BookImportError.damagedFile }
        let candidates = zip.paths.filter {
            let ext = ($0 as NSString).pathExtension.lowercased()
            return (ext == "txt" || ext == "text") && !$0.hasPrefix("__MACOSX/")
                && !($0 as NSString).lastPathComponent.hasPrefix(".")
        }
        let textPath = candidates.first { $0.lowercased() == "index.txt" }
            ?? candidates.max { (zip.size(of: $0) ?? 0, $1) < (zip.size(of: $1) ?? 0, $0) }
        guard let textPath else { throw BookImportError.noText }
        guard (zip.size(of: textPath) ?? 0) <= UInt64(maxTextBytes) else { throw BookImportError.fileTooLarge }
        let data: Data
        do { data = try zip.data(at: textPath) }
        catch EPUBError.entryTooLarge, EPUBError.archiveTooLarge { throw BookImportError.fileTooLarge }
        catch { throw BookImportError.damagedFile }

        // Calibre writes metadata.opf at the root; any .opf will do.
        let opfPath = zip.paths.first { $0.lowercased() == "metadata.opf" }
            ?? zip.paths.first { ($0 as NSString).pathExtension.lowercased() == "opf" }
        guard let opfPath, let opfData = try? zip.data(at: opfPath),
              let root = try? XMLTreeBuilder.parse(opfData, what: "metadata.opf"),
              let package = try? EPUBParser.parsePackage(root, opfPath: opfPath, fallbackTitle: fallbackTitle) else {
            return (data, nil)
        }
        let details = EPUBMetadataReader.parseDetails(root, fallbackTitle: package.metadata.title)
        let cover = EPUBMetadataReader.findCover(root: root, package: package, opfPath: opfPath, zip: zip)
        return (data, (details, package.metadata, cover))
    }
}

/// Paragraphs, headings and chapters of a plain text (#162). Pure functions, unit-tested on their own.
enum PlainTextLayout {
    struct Paragraph: Equatable {
        var text: String
        /// Source lines joined into it (a heading is a paragraph of one line).
        var lineCount: Int
        var style: BlockStyle = .paragraph
    }

    struct Heading: Equatable {
        /// 1 for a part / book / volume, 2 for a chapter.
        var level: Int
        var isStrong: Bool
    }

    struct TextChapter: Equatable {
        var title: String?
        var heading: Heading?
        var paragraphs: [Paragraph]
    }

    struct Structure: Equatable {
        var chapters: [TextChapter]
    }

    /// Paragraphs longer than this are cut at a sentence end (a whole book on one line stays readable).
    static let maxParagraphLength = 3000
    /// Without headings, a text longer than this is cut into chapters of about `sizeChapterLength`.
    static let singleChapterLimit = 60_000
    static let sizeChapterLength = 40_000

    // MARK: Paragraphs

    /// Paragraphs of a text: blank lines separate them; hard-wrapped lines (most lines close to one width) are
    /// joined until a blank line, an indented line, a short line or a heading; otherwise every line is one.
    static func paragraphs(_ text: String) -> [Paragraph] {
        let rawLines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        var lines: [(text: Substring, indented: Bool, length: Int)] = []
        lines.reserveCapacity(rawLines.count)
        var lengths: [Int] = []
        var indentedCount = 0
        for raw in rawLines {
            var line = raw
            while let last = line.last, last.isWhitespace { line = line.dropLast() }
            let body = line.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
            let indented = body.startIndex != line.startIndex && !body.isEmpty
            let length = body.count
            lines.append((body, indented, length))
            if length > 0 {
                lengths.append(length)
                if indented { indentedCount += 1 }
            }
        }
        guard !lengths.isEmpty else { return [] }

        // Hard wrapping: most lines end near the same width.
        let sorted = lengths.sorted()
        let width = sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
        // Lines that continue onto a next line: in wrapped text most of them end near the width; in text with one
        // paragraph per line there are no such lines, or their lengths are all over the place (or far above 140).
        var continued = 0, continuedNearWidth = 0
        for i in lines.indices.dropLast() where lines[i].length > 0 && lines[i + 1].length > 0 {
            continued += 1
            if lines[i].length * 4 >= width * 3 { continuedNearWidth += 1 }
        }
        let hardWrapped = continued >= 2 && (50...140).contains(width) && continuedNearWidth * 5 >= continued * 2
        // Indentation marks paragraph starts only when some lines, but not nearly all, are indented.
        let indentationMarksStarts = indentedCount * 20 >= lengths.count && indentedCount * 10 < lengths.count * 9

        var out: [Paragraph] = []
        var current: [Substring] = []
        func flush() {
            guard !current.isEmpty else { return }
            var joined = ""
            for (i, line) in current.enumerated() {
                let collapsed = collapse(line)
                if i > 0 {
                    // "well-" + "known": a hyphen at a line end joins without a space.
                    if let last = joined.last, last == "-", joined.dropLast().last?.isLetter == true {} else { joined += " " }
                }
                joined += collapsed
            }
            for piece in split(joined) { out.append(Paragraph(text: piece, lineCount: current.count)) }
            current = []
        }
        for (i, line) in lines.enumerated() {
            if line.length == 0 { flush(); continue }
            guard hardWrapped else { current = [line.text]; flush(); continue }
            if !current.isEmpty, (indentationMarksStarts && line.indented) || heading(line.text) != nil {
                flush()
            }
            current.append(line.text)
            let next = i + 1 < lines.count ? lines[i + 1] : nil
            let isShort = line.length * 10 < width * 6
            if isShort || heading(line.text) != nil || next == nil { flush() }
        }
        flush()
        return out
    }

    /// Whitespace runs as one space.
    static func collapse(_ line: Substring) -> String {
        line.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// A paragraph longer than `maxParagraphLength` cut at sentence ends (else at spaces, else anywhere).
    static func split(_ text: String) -> [String] {
        guard text.count > maxParagraphLength else { return text.isEmpty ? [] : [text] }
        var pieces: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            guard let limit = rest.index(rest.startIndex, offsetBy: maxParagraphLength, limitedBy: rest.endIndex),
                  limit != rest.endIndex else {
                pieces.append(String(rest)); break
            }
            let half = rest.index(rest.startIndex, offsetBy: maxParagraphLength / 2)
            let window = rest[half..<limit]
            var cut = limit
            if let end = window.lastIndex(where: { ".!?…。！？".contains($0) }) {
                cut = rest.index(after: end)
            } else if let space = window.lastIndex(of: " ") {
                cut = space
            }
            let piece = rest[..<cut].trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty { pieces.append(piece) }
            rest = rest[cut...].drop(while: { $0 == " " })
        }
        return pieces
    }

    // MARK: Headings

    /// Words that start a chapter heading ("Chapter 3", "CAPÍTULO IV", "Kapitel eins"), with their level.
    static let chapterWords: [String: Int] = [
        "chapter": 2, "chapitre": 2, "capítulo": 2, "capitulo": 2, "kapitel": 2, "capitolo": 2, "capítol": 2,
        "hoofdstuk": 2, "rozdział": 2, "глава": 2,
        "part": 1, "partie": 1, "parte": 1, "teil": 1, "book": 1, "livre": 1, "libro": 1, "buch": 1, "volume": 1,
        "tome": 1, "часть": 1,
    ]
    /// Words that are a heading alone or followed by a title ("Prologue", "Epílogo: ...").
    static let standaloneWords: Set<String> = [
        "prologue", "epilogue", "prólogo", "epílogo", "prologo", "epilogo", "prolog", "epilog", "épilogue",
        "introduction", "préface", "preface", "prefacio", "vorwort", "afterword", "postface", "nachwort",
        "序章", "序", "楔子", "尾声", "尾聲", "终章", "終章", "序幕", "プロローグ", "エピローグ",
    ]
    static let cjkNumerals: Set<Character> = Set("0123456789０１２３４５６７８９一二三四五六七八九十百千万零〇两壹贰叁肆伍陆柒捌玖拾")
    static let cjkChapterMarks: [Character: Int] = ["章": 2, "節": 2, "节": 2, "回": 2, "話": 2, "话": 2,
                                                    "卷": 1, "部": 1, "篇": 1, "集": 1, "編": 1, "编": 1]

    /// The heading a single line is, if any: a chapter word with a number or a title, a CJK `第…章`, a roman
    /// numeral alone, or (weak) a line in capitals.
    static func heading(_ line: Substring) -> Heading? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 80 else { return nil }
        if let last = text.last, ",;".contains(last) { return nil }

        // 第一章, 第1章, 第十二回, 第三卷 ...
        if text.hasPrefix("第") {
            let afterMark = text.dropFirst()
            let digits = afterMark.prefix(while: { cjkNumerals.contains($0) })
            if !digits.isEmpty, let mark = afterMark.dropFirst(digits.count).first, let level = cjkChapterMarks[mark] {
                return Heading(level: level, isStrong: true)
            }
        }
        let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == ":" || $0 == "-" || $0 == "—" })
        if let first = words.first?.lowercased() {
            if let level = chapterWords[first], words.count >= 2, text.count <= 70 {
                let token = words[1].trimmingCharacters(in: .punctuationCharacters)
                if !token.isEmpty, token.first!.isNumber || isRomanNumeral(token.uppercased()) || token.first!.isLetter {
                    return Heading(level: level, isStrong: true)
                }
            }
            if standaloneWords.contains(first.trimmingCharacters(in: .punctuationCharacters)) { return Heading(level: 2, isStrong: true) }
        }
        // A roman numeral alone: "IV", "XII."
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: ".:"))
        if bare.count <= 10, bare == bare.uppercased(), isRomanNumeral(bare) { return Heading(level: 2, isStrong: true) }
        // A line in capitals: at least three letters, no lower-case one.
        if text.count <= 60 {
            let letters = text.filter { $0.isLetter }
            if letters.count >= 3, !letters.contains(where: { $0.isLowercase }),
               letters.filter({ $0.isUppercase }).count * 10 >= letters.count * 9 {
                return Heading(level: 2, isStrong: false)
            }
        }
        return nil
    }

    static func isRomanNumeral(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 10, s.allSatisfy({ "IVXLCDM".contains($0) }) else { return false }
        // Canonical form only, so "MIX" or "DIV" in a sentence-less line is still rare enough, and "IIII" is not.
        return s.range(of: "^M{0,3}(CM|CD|D?C{0,3})(XC|XL|L?X{0,3})(IX|IV|V?I{0,3})$", options: .regularExpression) != nil
    }

    // MARK: Chapters

    static func structure(_ text: String) -> Structure {
        var paragraphs = paragraphs(text)
        guard !paragraphs.isEmpty else { return Structure(chapters: []) }

        // Candidate headings: paragraphs of a single line.
        var candidates: [Int: Heading] = [:]
        for (i, p) in paragraphs.enumerated() where p.lineCount == 1 {
            if let h = heading(Substring(p.text)) { candidates[i] = h }
        }
        var strong = candidates.filter { $0.value.isStrong }
        var chosen: [Int: Heading]
        if !strong.isEmpty {
            // A table of contents is a run of headings with no text between them: those stay paragraphs.
            strong = dropRuns(strong, count: paragraphs.count)
            chosen = strong
        } else {
            let caps = dropRuns(candidates, count: paragraphs.count)
            chosen = caps.count >= 2 && caps.count * 3 <= paragraphs.count ? caps : [:]
        }

        guard !chosen.isEmpty else { return Structure(chapters: bySize(paragraphs)) }

        var chapters: [TextChapter] = []
        var current = TextChapter(title: nil, heading: nil, paragraphs: [])
        var i = 0
        while i < paragraphs.count {
            if let h = chosen[i] {
                if !current.paragraphs.isEmpty { chapters.append(current) }
                paragraphs[i].style = h.level == 1 ? .heading1 : .heading2
                var title = paragraphs[i].text
                var body = [paragraphs[i]]
                // A short line in capitals right after a chapter heading is its title ("CHAPTER I." "A SCANDAL").
                if h.isStrong, i + 1 < paragraphs.count, chosen[i + 1] == nil, paragraphs[i + 1].lineCount == 1,
                   let sub = candidates[i + 1], !sub.isStrong {
                    var subtitle = paragraphs[i + 1]
                    subtitle.style = .heading3
                    body.append(subtitle)
                    let separator = title.last.map { ".:".contains($0) } == true ? " " : ": "
                    title += separator + subtitle.text
                    i += 1
                }
                current = TextChapter(title: title, heading: h, paragraphs: body)
            } else {
                current.paragraphs.append(paragraphs[i])
            }
            i += 1
        }
        if !current.paragraphs.isEmpty { chapters.append(current) }
        return Structure(chapters: chapters)
    }

    /// Removes runs of three or more headings with no other paragraph between them (a table of contents). The
    /// last heading of a run that text follows is kept: it is the first real chapter, right after the contents.
    static func dropRuns(_ headings: [Int: Heading], count: Int) -> [Int: Heading] {
        var kept = headings
        var run: [Int] = []
        func end(textFollows: Bool) {
            if run.count >= 3 {
                if textFollows { run.removeLast() }
                run.forEach { kept[$0] = nil }
            }
            run = []
        }
        for i in 0..<count {
            if headings[i] != nil { run.append(i) } else { end(textFollows: true) }
        }
        end(textFollows: false)
        return kept
    }

    /// One chapter for a short text; chapters of about `sizeChapterLength` characters, cut between paragraphs,
    /// for a long one.
    static func bySize(_ paragraphs: [Paragraph]) -> [TextChapter] {
        let total = paragraphs.reduce(0) { $0 + $1.text.count }
        guard total > singleChapterLimit else { return [TextChapter(title: nil, heading: nil, paragraphs: paragraphs)] }
        var chapters: [TextChapter] = []
        var current: [Paragraph] = []
        var length = 0
        for p in paragraphs {
            current.append(p)
            length += p.text.count
            if length >= sizeChapterLength {
                chapters.append(TextChapter(title: nil, heading: nil, paragraphs: current))
                current = []
                length = 0
            }
        }
        if !current.isEmpty { chapters.append(TextChapter(title: nil, heading: nil, paragraphs: current)) }
        return chapters
    }

    // MARK: Metadata

    /// "Title:" and "Author:" from a Project Gutenberg header, when the text has one.
    static func gutenbergHeader(_ text: String) -> (title: String?, author: String?) {
        let head = text.prefix(6000)
        guard head.range(of: "Project Gutenberg", options: .caseInsensitive) != nil else { return (nil, nil) }
        var title: String?
        var author: String?
        for line in head.split(whereSeparator: { $0.isNewline }).prefix(80) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if title == nil, trimmed.hasPrefix("Title:") {
                title = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else if author == nil, trimmed.hasPrefix("Author:") {
                author = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            }
            if trimmed.hasPrefix("*** START") { break }
        }
        return (title?.isEmpty == false ? title : nil, author?.isEmpty == false ? author : nil)
    }
}
