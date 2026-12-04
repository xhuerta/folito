import Foundation

/// FB2 and FBZ / `.fb2.zip` (#162). The XML is decoded from its declared encoding (`FB2Encoding`), read strictly or,
/// when malformed, leniently, and converted by `FB2Converter`:
/// - metadata, series, annotation and cover come from `<description>` (`FB2Description`); without one the title is
///   the file name;
/// - every `<section>` starts a chapter, and titled sections make the table of contents, nested like the sections;
/// - `<a type="note">` links into a notes body become footnotes (#66) and that body leaves the reading flow;
/// - `<image>`s become image blocks (#71) with the pictures of the `<binary>` elements.
///
/// Positions: chapter N is `DocFragment[N]` and each block's XPointer names its element by its index in the
/// chapter, like TXT. KOReader's FB2 XPointers (`/FictionBook/body/section/...`) differ, so KOSync positions of
/// FB2 books are only as good as the percentage; Folito's own positions (watch, iPhone) are exact.
public struct FB2Importer: BookFormatImporter {
    public let formats: Set<BookFormat> = [.fb2, .fbz]
    /// Larger files are refused (`BookImportError.fileTooLarge`). FB2 keeps its pictures in base64, so an
    /// illustrated novel can be tens of MB.
    public static let maxFileBytes = 64 * 1024 * 1024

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
        let data = format == .fbz ? try Self.readFBZ(at: url) : try Self.readFile(at: url)
        guard !data.isEmpty else { throw BookImportError.emptyFile }
        let text = FB2Encoding.decode(data).text
        guard let root = FB2TreeBuilder.parse(text) else { throw BookImportError.damagedFile }

        let info = FB2Description(root, fallbackTitle: Self.title(fromFileName: fileName))
        let binaries = FB2Binaries(root)
        var converter = FB2Converter(xpointers: xpointers, binaries: binaries, coverID: info.coverID,
                                     embedder: ImageEmbedder(preparer: imagePreparer, limits: imageLimits))
        converter.convert(root)
        guard !converter.chapters.isEmpty else { throw BookImportError.noText }

        let toc = converter.toc.isEmpty ? nil : converter.toc
        let images = converter.embedder.images
        let book = ProcessedBook(metadata: info.metadata, documentHash: try identity.partialMD5(fileAt: url),
                                 metaHash: identity.metaHash(for: info.metadata), chapters: converter.chapters,
                                 totalCharacters: converter.offset, toc: toc, tocSource: toc == nil ? nil : .headings,
                                 images: images.isEmpty ? nil : images)
        let cover = info.coverID.flatMap { id in
            binaries.image(id).map { EPUBCover(data: $0.data, mediaType: $0.mediaType, path: "#" + id, source: .metaCover) }
        }
        return ImportedBook(book: book, format: format, details: info.details, cover: cover)
    }

    /// The title a book without one gets: the file name without `.fb2`, `.fbz` or `.fb2.zip`.
    static func title(fromFileName name: String) -> String {
        var base = (name as NSString).lastPathComponent
        for suffix in [".fb2.zip", ".fbz", ".fb2", ".zip"] where base.lowercased().hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            break
        }
        return BookImporter.title(fromFileName: base + ".fb2") ?? ""
    }

    static func readFile(at url: URL) throws -> Data {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size <= maxFileBytes else { throw BookImportError.fileTooLarge }
        do { return try Data(contentsOf: url) } catch { throw EPUBError.invalidArchive }
    }

    /// The `.fb2` entry of an FBZ (the largest, when there are several).
    static func readFBZ(at url: URL) throws -> Data {
        let zip: ZipReader
        do { zip = try ZipReader(url: url) } catch { throw BookImportError.damagedFile }
        let candidates = zip.paths.filter {
            ($0 as NSString).pathExtension.lowercased() == "fb2" && !$0.hasPrefix("__MACOSX/")
                && !($0 as NSString).lastPathComponent.hasPrefix(".")
        }
        guard let path = candidates.max(by: { (zip.size(of: $0) ?? 0, $1) < (zip.size(of: $1) ?? 0, $0) }) else {
            throw BookImportError.unrecognizedFormat
        }
        guard (zip.size(of: path) ?? 0) <= UInt64(maxFileBytes) else { throw BookImportError.fileTooLarge }
        do { return try zip.data(at: path) }
        catch EPUBError.entryTooLarge, EPUBError.archiveTooLarge { throw BookImportError.fileTooLarge }
        catch { throw BookImportError.damagedFile }
    }
}

/// Turns the bodies of an FB2 document into chapters, blocks, a TOC, notes and pictures.
struct FB2Converter {
    let xpointers: XPointerGenerating
    let binaries: FB2Binaries
    let coverID: String?
    var embedder: ImageEmbedder

    private(set) var chapters: [Chapter] = []
    private(set) var toc: [TOCEntry] = []
    /// Characters of all blocks so far (`Block.globalOffset`).
    private(set) var offset = 0

    // The chapter being built.
    private var blocks: [Block] = []
    private var counts: [String: Int] = [:]
    private var chapterTitle: String?

    /// Notes by id, collected from the notes bodies.
    private var notes: [String: Note] = [:]

    struct Note {
        var paragraphs: [String]
        var kind: NoteKind
        /// Index of the notes body that holds it.
        var body: Int
    }

    init(xpointers: XPointerGenerating, binaries: FB2Binaries, coverID: String?, embedder: ImageEmbedder) {
        self.xpointers = xpointers
        self.binaries = binaries
        self.coverID = coverID
        self.embedder = embedder
    }

    /// A body of notes or comments (`<body name="notes">`), rather than more text to read.
    static func isNotesBody(_ body: FB2Element) -> Bool {
        let name = (body.attributes["name"] ?? "").lowercased()
        return name.contains("note") || name.contains("comment")
    }

    mutating func convert(_ root: FB2Element) {
        let bodies = root.children("body")
        guard let main = bodies.first else { return }
        let rest = bodies.dropFirst()
        let noteBodies = rest.filter(Self.isNotesBody)
        let readingBodies = [main] + rest.filter { !Self.isNotesBody($0) }

        for (index, body) in noteBodies.enumerated() {
            let kind: NoteKind = (body.attributes["name"] ?? "").lowercased().contains("comment") ? .endnote : .footnote
            collectNotes(in: body, kind: kind, body: index)
        }
        // A notes body that something refers to is shown in place (footnotes) and leaves the flow; one nothing
        // refers to stays readable at the end of the book.
        var referenced = Set<Int>()
        for body in readingBodies {
            for link in body.descendants("a") {
                if let id = link.internalTarget, let note = notes[id] { referenced.insert(note.body) }
            }
        }
        for body in readingBodies { convertBody(body, isMain: body === main) }
        for (index, body) in noteBodies.enumerated() where !referenced.contains(index) {
            convertBody(body, isMain: false)
        }
    }

    // MARK: - Structure

    private mutating func convertBody(_ body: FB2Element, isMain: Bool) {
        finishChapter()
        var sectionTOCDepth = 0
        for item in body.content {
            guard case .element(let child) = item else {
                looseText(item)
                continue
            }
            switch child.name {
            case "title":
                // The main body's title is the book's title page; another body's title ("Notes") is a TOC entry.
                if !isMain, let label = Self.titleLabel(child) {
                    chapterTitle = label
                    toc.append(TOCEntry(title: label, depth: 0, position: currentPosition))
                    sectionTOCDepth = 1
                }
                titleBlocks(child, style: .heading1)
            case "section":
                convertSection(child, depth: 1, tocDepth: sectionTOCDepth)
                finishChapter()
            default:
                flow(child, depth: 0, style: .paragraph)
            }
        }
        finishChapter()
    }

    private mutating func convertSection(_ section: FB2Element, depth: Int, tocDepth: Int) {
        finishChapter()
        var childTOCDepth = tocDepth
        if let title = section.child("title"), let label = Self.titleLabel(title) {
            chapterTitle = label
            toc.append(TOCEntry(title: label, depth: tocDepth, position: currentPosition))
            childTOCDepth += 1
        }
        for item in section.content {
            guard case .element(let child) = item else {
                looseText(item)
                continue
            }
            switch child.name {
            case "title":
                titleBlocks(child, style: Self.heading(depth + 1))
            case "section":
                convertSection(child, depth: depth + 1, tocDepth: childTOCDepth)
                finishChapter()  // text after a subsection (not schema-valid) starts a chapter of its own
            default:
                flow(child, depth: depth, style: .paragraph)
            }
        }
    }

    /// Text directly in a body or section (not schema-valid, or left there when too deep a nesting was flattened)
    /// is a paragraph of its own.
    private mutating func looseText(_ item: FB2Element.Content) {
        guard case .text(let text) = item, text.contains(where: { !$0.isWhitespace }) else { return }
        emitText(text, style: .paragraph)
    }

    /// Where the next block of the chapter being built will be.
    private var currentPosition: BookPosition { BookPosition(chapterIndex: chapters.count, blockIndex: blocks.count) }

    private mutating func finishChapter() {
        if !blocks.isEmpty {
            chapters.append(Chapter(spineIndex: chapters.count + 1, title: chapterTitle, blocks: blocks))
        }
        blocks = []
        counts = [:]
        chapterTitle = nil
    }

    static func heading(_ level: Int) -> BlockStyle {
        switch level {
        case ...1: return .heading1
        case 2: return .heading2
        case 3: return .heading3
        case 4: return .heading4
        case 5: return .heading5
        default: return .heading6
        }
    }

    /// A title's paragraphs as one TOC label ("Chapter 1. The Harbour").
    static func titleLabel(_ title: FB2Element) -> String? {
        let lines = title.children("p").map(\.collapsedText).filter { !$0.isEmpty }
        let parts = lines.isEmpty ? [title.collapsedText].filter { !$0.isEmpty } : lines
        guard var label = parts.first else { return nil }
        for part in parts.dropFirst() {
            label += (label.last.map { ".:!?…".contains($0) } == true ? " " : ". ") + part
        }
        return TOCBuilder.label(label)
    }

    // MARK: - Text

    private mutating func titleBlocks(_ title: FB2Element, style: BlockStyle) {
        let lines = title.children("p")
        if lines.isEmpty {
            paragraph(title, style: style)
        } else {
            for line in lines { paragraph(line, style: style) }
        }
    }

    /// Block-level content: paragraphs, subtitles, epigraphs, citations, poems, tables, pictures.
    private mutating func flow(_ element: FB2Element, depth: Int, style: BlockStyle) {
        switch element.name {
        case "p", "text-author", "date":
            paragraph(element, style: style)
        case "subtitle":
            paragraph(element, style: Self.heading(depth + 2))
        case "title":
            titleBlocks(element, style: Self.heading(depth + 2))
        case "empty-line":
            break
        case "image":
            image(element)
        case "epigraph", "cite", "annotation":
            for child in element.elements { flow(child, depth: depth, style: .quote) }
        case "poem":
            for child in element.elements {
                if child.name == "stanza" { stanza(child, depth: depth) } else { flow(child, depth: depth, style: .quote) }
            }
        case "stanza":
            stanza(element, depth: depth)
        case "table":
            for row in element.descendants("tr") {
                let cells = row.elements.map(\.collapsedText).filter { !$0.isEmpty }
                if !cells.isEmpty { emitText(cells.joined(separator: " · "), style: style) }
            }
        case "section":
            convertSection(element, depth: depth + 1, tocDepth: toc.last.map { $0.depth + 1 } ?? 0)
        default:
            // Something the schema does not allow here: its blocks if it has any, else its text.
            let inner = element.elements.filter { ["p", "poem", "cite", "epigraph", "image", "subtitle", "table"].contains($0.name) }
            if inner.isEmpty { paragraph(element, style: style) } else { inner.forEach { flow($0, depth: depth, style: style) } }
        }
    }

    /// A stanza is one block, its verses separated by line breaks.
    private mutating func stanza(_ stanza: FB2Element, depth: Int) {
        var buffer = TextAccumulator()
        var refs: [NoteReference] = []
        for child in stanza.elements {
            switch child.name {
            case "title", "subtitle":
                flow(child, depth: depth, style: .quote)
            case "v":
                buffer.lineBreak()
                inline(child, bold: false, italic: false, into: &buffer, notes: &refs)
            default:
                break
            }
        }
        emit(buffer, style: .quote, notes: refs)
    }

    private mutating func paragraph(_ element: FB2Element, style: BlockStyle) {
        var buffer = TextAccumulator()
        var refs: [NoteReference] = []
        inline(element, bold: false, italic: false, into: &buffer, notes: &refs)
        emit(buffer, style: style, notes: refs)
    }

    private func inline(_ element: FB2Element, bold: Bool, italic: Bool, into buffer: inout TextAccumulator,
                        notes refs: inout [NoteReference]) {
        for item in element.content {
            switch item {
            case .text(let s):
                buffer.append(s, bold: bold, italic: italic)
            case .element(let e):
                switch e.name {
                case "strong":
                    inline(e, bold: true, italic: italic, into: &buffer, notes: &refs)
                case "emphasis":
                    inline(e, bold: bold, italic: true, into: &buffer, notes: &refs)
                case "a":
                    if let id = e.internalTarget, let note = notes[id] {
                        noteReference(e, note: note, bold: bold, italic: italic, into: &buffer, notes: &refs)
                    } else {
                        inline(e, bold: bold, italic: italic, into: &buffer, notes: &refs)
                    }
                case "image":
                    break  // inline pictures (usually tiny glyphs) are left out
                default:
                    inline(e, bold: bold, italic: italic, into: &buffer, notes: &refs)
                }
            }
        }
    }

    private func noteReference(_ link: FB2Element, note: Note, bold: Bool, italic: Bool,
                               into buffer: inout TextAccumulator, notes refs: inout [NoteReference]) {
        let raw = link.textContent
        let marker = link.collapsedText
        guard !marker.isEmpty else { return }
        if raw.first?.isWhitespace == true { buffer.append(" ", bold: bold, italic: italic) }
        let start = buffer.nextUTF16Offset
        buffer.append(marker, bold: bold, italic: italic)
        if raw.last?.isWhitespace == true { buffer.append(" ", bold: bold, italic: italic) }
        let label = NoteResolver.markerLabel(marker)?.label ?? (marker.count <= 8 ? marker : "")
        let text = NoteResolver.noteText(note.paragraphs, label: label.isEmpty ? nil : label)
        guard !text.isEmpty else { return }
        refs.append(NoteReference(location: start, length: buffer.utf16Count - start, label: label, kind: note.kind,
                                  text: text))
    }

    private mutating func emitText(_ text: String, style: BlockStyle) {
        var buffer = TextAccumulator()
        buffer.append(text, bold: false, italic: false)
        emit(buffer, style: style, notes: [])
    }

    private mutating func emit(_ buffer: TextAccumulator, style: BlockStyle, notes refs: [NoteReference]) {
        guard !buffer.isEmpty else { return }
        let element: String
        switch style {
        case .heading1: element = "h1"
        case .heading2: element = "h2"
        case .heading3: element = "h3"
        case .heading4: element = "h4"
        case .heading5: element = "h5"
        case .heading6: element = "h6"
        default: element = "p"
        }
        append(Block(text: buffer.text, style: style, spans: buffer.spans,
                     xpointer: xpointer(element, textOffset: 0), globalOffset: offset,
                     notes: refs.isEmpty ? nil : refs))
        offset += buffer.text.count
    }

    private mutating func xpointer(_ element: String, textOffset: Int?) -> String {
        let index = (counts[element] ?? 0) + 1
        counts[element] = index
        return xpointers.xpointer(spineIndex: chapters.count + 1, path: [PathStep(name: element, index: index)],
                                  textOffset: textOffset)
    }

    private mutating func append(_ block: Block) { blocks.append(block) }

    // MARK: - Pictures

    /// An `<image l:href="#id">` as an image block (#71). The cover is not repeated in the text; decoration
    /// (ornaments, rules) is left out; a missing or unreadable picture leaves its description, if any.
    private mutating func image(_ element: FB2Element) {
        let alt = ImagePlacer.collapsed(element.attributes["alt"] ?? element.attributes["title"])
        guard let id = element.internalTarget else {
            if let alt { appendImage(BlockImage(id: nil, alt: alt)) }
            return
        }
        if id == coverID { return }
        if let kept = embedder.image(forPath: id) {
            appendImage(BlockImage(id: kept.id, width: kept.width, height: kept.height, alt: alt))
            return
        }
        guard let picture = binaries.image(id) else {
            if let alt { appendImage(BlockImage(id: nil, alt: alt)) }
            return
        }
        let size = ImageHeader.pixelSize(of: picture.data)
        if ImageFilter.isDecorative(size: size, alt: element.attributes["alt"], inLink: false, presentational: false) {
            return
        }
        if !embedder.wasRefused(id), let kept = embedder.embed(path: id, data: picture.data, mediaType: picture.mediaType) {
            appendImage(BlockImage(id: kept.id, width: kept.width, height: kept.height, alt: alt))
        } else {
            // SVG, damaged or over the cap: the block shows the description (or "Image") in its place.
            appendImage(BlockImage(id: nil, alt: alt))
        }
    }

    private mutating func appendImage(_ image: BlockImage) {
        append(Block(text: "", style: .paragraph, xpointer: xpointer("img", textOffset: nil), globalOffset: offset,
                     image: image))
    }

    // MARK: - Notes

    /// Every element with an id in a notes body: a `<section id>` is one note (its paragraphs without the title,
    /// which is usually the number), any other element its own text.
    private mutating func collectNotes(in body: FB2Element, kind: NoteKind, body index: Int) {
        func walk(_ element: FB2Element) {
            for child in element.elements {
                if let id = child.id, notes[id] == nil {
                    let paragraphs = child.name == "section" ? Self.noteParagraphs(child) : [child.collapsedText]
                    if !paragraphs.allSatisfy(\.isEmpty) { notes[id] = Note(paragraphs: paragraphs, kind: kind, body: index) }
                }
                walk(child)
            }
        }
        walk(body)
    }

    static func noteParagraphs(_ section: FB2Element) -> [String] {
        var out: [String] = []
        func walk(_ element: FB2Element) {
            for child in element.elements {
                switch child.name {
                case "title": continue
                case "p", "v", "subtitle", "text-author", "date":
                    let text = child.collapsedText
                    if !text.isEmpty { out.append(text) }
                case "empty-line", "image": continue
                default: walk(child)
                }
            }
        }
        walk(section)
        if out.isEmpty, let title = section.child("title") {
            out = title.children("p").map(\.collapsedText).filter { !$0.isEmpty }
        }
        return out
    }
}
