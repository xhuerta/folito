import Foundation

/// HTML and HTMLZ (#162). Real-world HTML is read leniently (unclosed `<p>` and `<br>`, HTML entities, upper-case
/// tags, no `<html>` / `<body>`), and its text goes through the same extraction as EPUB chapters (`BlockExtractor`:
/// blocks, emphasis, images, links), with `<head>`, `<nav>`, `<script>` and `<style>` left out. Footnote links
/// inside the page (`href="#fn1"`) become notes with the EPUB rules (`NoteResolver`).
///
/// Chapters start at the `<h1>` / `<h2>` headings (`<h3>` when there are neither); without headings the page is one
/// chapter. Headings with no text between them stay in one chapter, each with its TOC entry.
///
/// Positions: chapter N is `DocFragment[N]` and each block's XPointer is its element path below `<body>`, as for TXT
/// books. KOReader reads an HTML file as one document, so KOSync positions of HTML books are only as good as the
/// percentage; Folito's own positions (watch, iPhone) are exact.
///
/// HTMLZ (Calibre): the zip's `index.html` (else its largest page), with title, author and cover from its
/// `metadata.opf` (read as for TXTZ) and the pictures the page shows from the zip. A bare `.html` has no files
/// next to it: its pictures leave their alt text, if any.
public struct HTMLImporter: BookFormatImporter {
    public let formats: Set<BookFormat> = [.html, .htmlz]
    /// Larger pages are refused (`BookImportError.fileTooLarge`): a novel in HTML is a few MB.
    public static let maxHTMLBytes = 32 * 1024 * 1024

    private let identity: DocumentIdentifying
    private let xpointers: XPointerGenerating
    private let imagePreparer: ImagePreparing
    private let imageLimits: ImageLimits

    public init(identity: DocumentIdentifying = DocumentIdentity(),
                xpointers: XPointerGenerating = XPointerGenerator(),
                imagePreparer: ImagePreparing = EPUBParser.defaultImagePreparer,
                imageLimits: ImageLimits = .watch) {
        self.identity = identity
        self.xpointers = xpointers
        self.imagePreparer = imagePreparer
        self.imageLimits = imageLimits
    }

    public func importBook(at url: URL, format: BookFormat, fileName: String) throws -> ImportedBook {
        let fallbackTitle = BookImporter.title(fromFileName: fileName) ?? ""
        let data: Data
        let documentPath: String
        var opf: CalibreOPF?
        var zip: ZipReader?
        if format == .htmlz {
            let page = try Self.readHTMLZ(at: url, fallbackTitle: fallbackTitle)
            (data, documentPath, opf, zip) = (page.data, page.path, page.opf, page.zip)
        } else {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            guard size <= Self.maxHTMLBytes else { throw BookImportError.fileTooLarge }
            do { data = try Data(contentsOf: url) } catch { throw EPUBError.invalidArchive }
            documentPath = "index.html"
        }
        guard !data.isEmpty else { throw BookImportError.emptyFile }
        let text = HTMLPage.decode(data)
        guard TextEncodingDetector.looksLikeText(text) else { throw BookImportError.unrecognizedFormat }

        let page = HTMLPage.extract(text)
        // Pictures (#71): from the zip of an HTMLZ; a bare page has no files next to it.
        var imageReadsStopped = false
        var placer = ImagePlacer(embedder: ImageEmbedder(preparer: imagePreparer, limits: imageLimits),
                                 coverPath: opf?.cover?.path, coverIsGuessed: false) { path in
            guard let zip, !imageReadsStopped, zip.contains(path) else { return nil }
            do { return try zip.data(at: path) }
            catch EPUBError.archiveTooLarge { imageReadsStopped = true; return nil }
            catch { return nil }
        }
        var blocks = page.blocks
        var dropped: Set<Int> = []
        var textSeen = false
        for (bi, raw) in blocks.enumerated() {
            guard let image = raw.image else { textSeen = true; continue }
            if let placed = placer.place(image, documentPath: documentPath, atBookStart: !textSeen) {
                blocks[bi].placedImage = placed
            } else {
                dropped.insert(bi)
            }
        }
        var anchors = page.anchors
        if !dropped.isEmpty { (blocks, anchors) = EPUBParser.dropping(dropped, from: blocks, anchors: anchors) }

        let resolution = NoteResolver.resolve([ExtractedDocument(path: documentPath, blocks: blocks, anchors: anchors)])
        var hidden = resolution.hidden[0]
        if hidden.count >= blocks.count { hidden = [] }
        var pieces: [HTMLLayout.Piece] = []
        for (bi, raw) in blocks.enumerated() where !hidden.contains(bi) {
            pieces += HTMLLayout.pieces(of: raw, notes: resolution.notes[0][bi])
        }
        guard pieces.contains(where: { !$0.text.isEmpty || $0.image != nil }) else { throw BookImportError.noText }

        var metadata: BookMetadata
        if let opf {
            metadata = opf.metadata
        } else {
            let firstH1 = pieces.first { $0.style == .heading1 && !$0.isNote }?.text
            let title = [page.title, firstH1].compactMap { $0.map(HTMLPage.collapsed) }.first { !$0.isEmpty }
            metadata = BookMetadata(title: title ?? fallbackTitle, authors: page.author.map { [$0] } ?? [],
                                    language: page.language)
        }
        if metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { metadata.title = fallbackTitle }

        let built = build(pieces)
        let book = ProcessedBook(metadata: metadata, documentHash: try identity.partialMD5(fileAt: url),
                                 metaHash: identity.metaHash(for: metadata), chapters: built.chapters,
                                 totalCharacters: built.totalCharacters, toc: built.toc,
                                 tocSource: built.toc == nil ? nil : .headings,
                                 images: placer.embedder.images.isEmpty ? nil : placer.embedder.images)
        var details = opf?.details
        if details != nil, details?.title.isEmpty == true { details?.title = metadata.title }
        return ImportedBook(book: book, format: format, details: details, cover: opf?.cover)
    }

    // MARK: - Chapters

    func build(_ pieces: [HTMLLayout.Piece]) -> (chapters: [Chapter], totalCharacters: Int, toc: [TOCEntry]?) {
        let levels = HTMLLayout.chapterLevels(pieces)
        var groups: [(title: String?, pieces: [HTMLLayout.Piece])] = []
        var tocMarks: [(chapter: Int, block: Int, level: Int, title: String)] = []
        for piece in pieces {
            if let level = piece.headingLevel, levels.contains(level), !piece.isNote, !piece.text.isEmpty {
                // Headings with nothing but headings before them in the chapter (a part title, then its first
                // chapter) stay together.
                let onlyHeadings = groups.last?.pieces.allSatisfy { $0.headingLevel != nil } ?? false
                if groups.isEmpty || !onlyHeadings {
                    groups.append((piece.text, []))
                }
                tocMarks.append((groups.count - 1, groups[groups.count - 1].pieces.count, level, piece.text))
            } else if groups.isEmpty {
                groups.append((nil, []))
            }
            groups[groups.count - 1].pieces.append(piece)
        }

        var chapters: [Chapter] = []
        var offset = 0
        for (ci, group) in groups.enumerated() {
            let spineIndex = ci + 1
            var blocks: [Block] = []
            blocks.reserveCapacity(group.pieces.count)
            for p in group.pieces {
                blocks.append(Block(text: p.text, style: p.style, spans: p.spans,
                                    xpointer: xpointers.xpointer(spineIndex: spineIndex, path: p.path,
                                                                 textOffset: p.image == nil ? 0 : nil),
                                    globalOffset: offset, notes: p.notes, image: p.image))
                offset += p.text.count
            }
            chapters.append(Chapter(spineIndex: spineIndex, title: group.title, blocks: blocks))
        }

        var toc: [TOCEntry] = []
        let topLevel = levels.min() ?? 1
        var previousDepth = -1
        for mark in tocMarks {
            let depth = min(max(mark.level - topLevel, 0), previousDepth + 1)
            toc.append(TOCEntry(title: TOCBuilder.label(mark.title), depth: depth,
                                position: BookPosition(chapterIndex: mark.chapter, blockIndex: mark.block)))
            previousDepth = depth
        }
        return (chapters, offset, toc.isEmpty ? nil : toc)
    }

    // MARK: - HTMLZ

    /// What Calibre's `metadata.opf` says about the book (the same reading as TXTZ).
    struct CalibreOPF {
        var details: EPUBDetails
        var metadata: BookMetadata
        var cover: EPUBCover?
    }

    /// The page of an HTMLZ (`index.html`, else the largest page), its path in the zip and its `metadata.opf`.
    static func readHTMLZ(at url: URL, fallbackTitle: String) throws
        -> (data: Data, path: String, opf: CalibreOPF?, zip: ZipReader) {
        let zip: ZipReader
        do { zip = try ZipReader(url: url) } catch { throw BookImportError.damagedFile }
        let pages = zip.paths.filter {
            ["html", "htm", "xhtml"].contains(($0 as NSString).pathExtension.lowercased()) && !$0.hasPrefix("__MACOSX/")
                && !($0 as NSString).lastPathComponent.hasPrefix(".")
        }
        let path = pages.first { $0.lowercased() == "index.html" }
            ?? pages.max { (zip.size(of: $0) ?? 0, $1) < (zip.size(of: $1) ?? 0, $0) }
        guard let path else { throw BookImportError.noText }
        guard (zip.size(of: path) ?? 0) <= UInt64(maxHTMLBytes) else { throw BookImportError.fileTooLarge }
        let data: Data
        do { data = try zip.data(at: path) }
        catch EPUBError.entryTooLarge, EPUBError.archiveTooLarge { throw BookImportError.fileTooLarge }
        catch { throw BookImportError.damagedFile }

        // Calibre writes metadata.opf at the root; any .opf will do.
        let opfPath = zip.paths.first { $0.lowercased() == "metadata.opf" }
            ?? zip.paths.first { ($0 as NSString).pathExtension.lowercased() == "opf" }
        guard let opfPath, let opfData = try? zip.data(at: opfPath),
              let root = try? XMLTreeBuilder.parse(opfData, what: "metadata.opf"),
              let package = try? EPUBParser.parsePackage(root, opfPath: opfPath, fallbackTitle: fallbackTitle) else {
            return (data, path, nil, zip)
        }
        let details = EPUBMetadataReader.parseDetails(root, fallbackTitle: package.metadata.title)
        let cover = EPUBMetadataReader.findCover(root: root, package: package, opfPath: opfPath, zip: zip)
        return (data, path, CalibreOPF(details: details, metadata: package.metadata, cover: cover), zip)
    }
}

// MARK: - Decoding and extraction

/// Decoding an HTML page and reading its text and head. Pure functions, unit-tested on their own.
enum HTMLPage {
    struct Extracted {
        var blocks: [RawBlock]
        var anchors: [String: AnchorTarget]
        /// `<title>`, as written.
        var title: String?
        /// `<meta name="author">` (or Dublin Core `creator`).
        var author: String?
        /// `lang` of `<html>`.
        var language: String?
    }

    /// The page's text: a byte-order mark first, then the charset the page declares (`<meta charset>`,
    /// `http-equiv` Content-Type or the XML declaration), else `TextEncodingDetector`.
    static func decode(_ data: Data) -> String {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) || bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            return TextEncodingDetector.decode(data).text
        }
        if let charset = declaredCharset(bytes) {
            switch charset {
            case "utf-8", "utf8", "unicode-1-1-utf-8":
                if let s = String(validatingUTF8Bytes: bytes) { return s }
            // HTML reads every Latin-1 label as Windows-1252.
            case "windows-1252", "cp1252", "iso-8859-1", "iso8859-1", "latin1", "l1", "iso-8859-15", "latin-1",
                 "us-ascii", "ascii", "x-cp1252":
                if String(validatingUTF8Bytes: bytes) == nil || !bytes.contains(where: { $0 >= 0x80 }) {
                    return TextEncodingDetector.windows1252(bytes).text
                }
                // Declared Latin-1 but valid UTF-8 with non-ASCII bytes: the declaration is stale (an editor saved
                // the page as UTF-8). UTF-8 below.
            default:
                if let encoding = foundationEncoding(charset), let s = String(data: data, encoding: encoding) { return s }
            }
        }
        return TextEncodingDetector.decode(data).text
    }

    /// The charset named in the first 4 KB: `<meta charset="…">`, `content="text/html; charset=…"` or
    /// `<?xml … encoding="…"?>`, lowercased.
    static func declaredCharset(_ bytes: [UInt8]) -> String? {
        let head = String(decoding: bytes.prefix(4096).map { $0 < 0x80 ? $0 : 0x20 }, as: UTF8.self).lowercased()
        for key in ["charset=", "encoding="] {
            var search = head.startIndex..<head.endIndex
            while let found = head.range(of: key, range: search) {
                search = found.upperBound..<head.endIndex
                // `encoding=` only in the XML declaration.
                if key == "encoding=", !head[..<found.lowerBound].hasSuffix(" ") || !head.hasPrefix("<?xml") { continue }
                let value = head[found.upperBound...].drop(while: { $0 == "\"" || $0 == "'" || $0 == " " })
                    .prefix(while: { $0.isLetter || $0.isNumber || "-_:.".contains($0) })
                if !value.isEmpty { return String(value) }
            }
        }
        return nil
    }

    static func foundationEncoding(_ charset: String) -> String.Encoding? {
        switch charset {
        case "utf-16", "utf-16le": return .utf16LittleEndian
        case "utf-16be": return .utf16BigEndian
        case "windows-1250", "cp1250": return .windowsCP1250
        case "windows-1251", "cp1251": return .windowsCP1251
        case "windows-1253", "cp1253": return .windowsCP1253
        case "windows-1254", "cp1254": return .windowsCP1254
        case "iso-8859-2", "latin2": return .isoLatin2
        case "shift_jis", "shift-jis", "sjis", "x-sjis", "windows-31j": return .shiftJIS
        case "euc-jp": return .japaneseEUC
        case "iso-2022-jp": return .iso2022JP
        default: return nil
        }
    }

    /// Whitespace runs as one space, trimmed.
    static func collapsed(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The page's blocks (every id located, for notes) and what its head says. Always the lenient reader: a page
    /// is seldom XML, and the strict parser stops quietly after the first element of a page without `<html>`.
    static func extract(_ text: String) -> Extracted {
        let filter = HTMLDocumentFilter(BlockExtractor(recordsAllIDs: true))
        LenientXMLReader.run(text, handler: filter)
        filter.inner.finish()
        let title = filter.title.map(collapsed).flatMap { $0.isEmpty ? nil : $0 }
        return Extracted(blocks: filter.inner.blocks, anchors: filter.inner.anchors, title: title,
                    author: filter.author, language: filter.language)
    }
}

/// Turns the event stream of an HTML page into what `BlockExtractor` expects from an XHTML chapter: one `<body>`
/// whatever the page has (none, or one inside an unclosed `<head>`), without `<head>`, `<title>`, `<nav>`,
/// `<meta>` and `<link>`. Reads the title, author and language on the way.
final class HTMLDocumentFilter: XMLEventHandler {
    let inner: BlockExtractor
    /// The `<title>` text (nil when the page has none).
    var title: String? { titleText }
    private(set) var author: String?
    private(set) var language: String?

    private enum Entry { case forwarded, dropped, skipped }
    /// One entry per open element, so every end tag is handled like its start tag.
    private var open: [Entry] = []
    /// Open skipped elements whose content is left out.
    private var skipDepth = 0
    private var titleText: String?
    private var capturingTitle = false
    private var hasContent = false

    /// Subtrees left out of the text (`BlockExtractor` already leaves out scripts, styles and SVG).
    static let skippedElements: Set<String> = ["head", "title", "nav", "frameset", "iframe"]
    /// Elements that hold nothing to read and would only cut a paragraph.
    static let droppedElements: Set<String> = ["html", "body", "meta", "link", "base", "basefont"]
    static let maxTitleLength = 1000

    init(_ inner: BlockExtractor) {
        self.inner = inner
        inner.startElement("body", attributes: [:])
    }

    func startElement(_ name: String, attributes: [String: String]) {
        switch name {
        case "html":
            if language == nil, let lang = attributes["lang"] ?? attributes["xml:lang"], !lang.isEmpty { language = lang }
        case "meta":
            let key = (attributes["name"] ?? "").lowercased()
            if author == nil, ["author", "dc.creator", "dcterms.creator", "creator"].contains(key),
               let content = attributes["content"].map(HTMLPage.collapsed), !content.isEmpty {
                author = content
            }
        case "body":
            // A page whose `<head>` (or `<title>`) is never closed: its body starts here all the same.
            skipDepth = 0
            capturingTitle = false
        case "title":
            // The page's own title, not one inside the text (an SVG's `<title>`).
            if titleText == nil, !hasContent {
                titleText = ""
                capturingTitle = true
            }
        default: break
        }
        if skipDepth > 0 || Self.skippedElements.contains(name) {
            skipDepth += 1
            open.append(.skipped)
        } else if Self.droppedElements.contains(name) {
            open.append(.dropped)
        } else {
            hasContent = true
            open.append(.forwarded)
            inner.startElement(name, attributes: attributes)
        }
    }

    func endElement(_ name: String) {
        // The readers report balanced events (the lenient one closes what it opened), so the stack matches.
        guard let entry = open.popLast() else { return }
        switch entry {
        case .forwarded: inner.endElement(name)
        case .dropped: break
        case .skipped:
            skipDepth = max(0, skipDepth - 1)
            if name == "title", capturingTitle { capturingTitle = false }
        }
    }

    func characters(_ text: String) {
        if capturingTitle, let current = titleText, current.count < Self.maxTitleLength { titleText = current + text }
        if skipDepth == 0 {
            if !hasContent, text.contains(where: { !$0.isWhitespace }) { hasContent = true }
            inner.characters(text)
        }
    }
}

// MARK: - Layout

/// Blocks of an HTML page as they go into chapters. Pure functions, unit-tested on their own.
enum HTMLLayout {
    struct Piece {
        var text: String
        var style: BlockStyle
        var spans: [StyleSpan]
        var notes: [NoteReference]?
        var path: [PathStep]
        var image: BlockImage?
        /// The block is (part of) a note: its headings never start a chapter.
        var isNote: Bool

        var headingLevel: Int? {
            switch style {
            case .heading1: return 1
            case .heading2: return 2
            case .heading3: return 3
            default: return nil
            }
        }
    }

    /// Blocks longer than this are cut (at a line break, else a sentence end, else a space), so a page that is
    /// one huge paragraph, or text held together by `<br>`, stays readable on the watch.
    static let maxBlockLength = 3000

    /// The heading levels that start chapters: h1 and h2, else h3, else none.
    static func chapterLevels(_ pieces: [Piece]) -> Set<Int> {
        let present = Set(pieces.filter { !$0.isNote && !$0.text.isEmpty }.compactMap(\.headingLevel))
        if present.contains(1) || present.contains(2) { return present.intersection([1, 2]) }
        return present.contains(3) ? [3] : []
    }

    /// One block as one piece, or a long one cut into several (each keeps its emphasis and notes; all keep the
    /// element's path, so a position in any of them syncs to the start of the element).
    static func pieces(of raw: RawBlock, notes: [NoteReference]?) -> [Piece] {
        let whole = Piece(text: raw.text, style: raw.style, spans: raw.spans, notes: notes, path: raw.path,
                          image: raw.placedImage, isNote: raw.note != nil)
        guard raw.image == nil, raw.text.count > maxBlockLength else { return [whole] }
        let text = raw.text
        return ranges(text).map { range in
            let start = text.utf16.distance(from: text.startIndex, to: range.lowerBound)
            let end = text.utf16.distance(from: text.startIndex, to: range.upperBound)
            let spans = raw.spans.compactMap { s -> StyleSpan? in
                let lo = max(s.location, start), hi = min(s.location + s.length, end)
                return hi > lo ? StyleSpan(location: lo - start, length: hi - lo, bold: s.bold, italic: s.italic) : nil
            }
            let kept = notes?.compactMap { n -> NoteReference? in
                guard n.location >= start, n.location + n.length <= end else { return nil }
                var moved = n
                moved.location -= start
                return moved
            }
            return Piece(text: String(text[range]), style: raw.style, spans: spans,
                         notes: kept?.isEmpty == false ? kept : nil, path: raw.path, image: nil, isNote: raw.note != nil)
        }
    }

    /// Ranges of `text` of at most about `maxBlockLength` characters: lines (split at "\n", which is dropped) are
    /// grouped up to the limit; a longer line is cut at sentence ends, else at spaces, else anywhere.
    static func ranges(_ text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var groupStart: String.Index?
        var groupEnd = text.startIndex
        var groupLength = 0
        func closeGroup() {
            if let s = groupStart, s < groupEnd { out.append(s..<groupEnd) }
            groupStart = nil
            groupLength = 0
        }
        var lineStart = text.startIndex
        while lineStart < text.endIndex {
            let lineEnd = text[lineStart...].firstIndex(of: "\n") ?? text.endIndex
            let length = text.distance(from: lineStart, to: lineEnd)
            if length > maxBlockLength {
                closeGroup()
                out += cut(text, lineStart..<lineEnd)
            } else if length > 0 {
                if groupStart != nil, groupLength + 1 + length > maxBlockLength { closeGroup() }
                if groupStart == nil { groupStart = lineStart; groupLength = length } else { groupLength += 1 + length }
                groupEnd = lineEnd
            }
            lineStart = lineEnd < text.endIndex ? text.index(after: lineEnd) : lineEnd
        }
        closeGroup()
        return out
    }

    /// A line longer than `maxBlockLength` cut into pieces (spaces at the cuts left out).
    static func cut(_ text: String, _ line: Range<String.Index>) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var start = line.lowerBound
        while start < line.upperBound {
            guard let limit = text.index(start, offsetBy: maxBlockLength, limitedBy: line.upperBound),
                  limit < line.upperBound else {
                out.append(start..<line.upperBound)
                break
            }
            let half = text.index(start, offsetBy: maxBlockLength / 2)
            let window = text[half..<limit]
            var end = limit
            if let mark = window.lastIndex(where: { ".!?…。！？".contains($0) }) {
                end = text.index(after: mark)
            } else if let space = window.lastIndex(of: " ") {
                end = space
            }
            out.append(start..<end)
            start = end
            while start < line.upperBound, text[start] == " " { start = text.index(after: start) }
        }
        return out
    }
}
