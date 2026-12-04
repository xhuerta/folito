import Foundation

/// DRM-free Mobipocket and Kindle books (#162): MOBI / PRC / AZW (Mobipocket 6, "KF7"), AZW3 (KF8, alone or after
/// the KF7 part of a combined file) and PalmDOC (`TEXtREAd`) texts.
///
/// - Container: a Palm database whose record 0 holds the PalmDOC header (compression: none, PalmDOC LZ77 or
///   HUFF/CDIC), the MOBI header and EXTH metadata (`MOBIContainer`). Text records lose their trailing entries
///   (multibyte overlap, TBS indexing) before they are decompressed.
/// - Encrypted books (the header's encryption field is not 0) are refused with `BookImportError.drmProtected`;
///   nothing is ever decrypted. Print Replica (AZW4) is a PDF inside: refused as fixed layout.
/// - KF8 is read when the file has it: the skeletons and fragments are put back together into XHTML parts, with
///   `kindle:embed` pictures and `kindle:pos` links (`MOBIMarkup.kf8`). A combined file whose KF8 part cannot be
///   read falls back to its KF7 part; a KF8-only file whose tables are damaged is `damagedFile`.
/// - KF7 text is HTML-like markup with `<mbp:pagebreak>`, `filepos` links and anchors and `recindex` pictures
///   (`MOBIMarkup.kf7`). PalmDOC text is plain text (read like a TXT book).
///
/// Then the parts go through the lenient HTML path (`HTMLPage`): blocks, emphasis, pictures (#71), and links
/// that point at notes become footnotes (`NoteResolver`, #66). Chapters start at every page break (KF7) or part
/// (KF8) and at every top-level NCX entry; a book without both is cut at its headings like an HTML page. The NCX
/// index gives the table of contents, else the headings.
///
/// Positions: chapter N is `DocFragment[N]` and each block's XPointer is its element path in its part, as for HTML
/// books. KOReader lays MOBI books out its own way (and does not read KF8), so KOSync positions of these books are
/// only as good as the percentage; Folito's own positions (watch, iPhone) are exact.
public struct MOBIImporter: BookFormatImporter {
    public let formats: Set<BookFormat> = [.mobi, .azw3]
    /// Larger files are refused (`BookImportError.fileTooLarge`): Kindle books keep their pictures in the file.
    public static let maxFileBytes = 128 * 1024 * 1024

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
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size <= Self.maxFileBytes else { throw BookImportError.fileTooLarge }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw EPUBError.invalidArchive }
        guard !data.isEmpty else { throw BookImportError.emptyFile }
        let file = try MOBIFile([UInt8](data))

        if file.isPalmDOC { return try importPalmDOC(file, url: url, format: format, fallbackTitle: fallbackTitle) }

        let read = try file.content()
        let header = read.header
        let codec = header.codec
        let exth = header.exth
        let coverOffset = exth.number(EXTH.coverOffset) ?? exth.number(EXTH.thumbnailOffset)
        let coverPath = coverOffset.flatMap { read.resources.path(Int($0) + 1) }

        let converted = try convert(read.content, coverPath: coverPath, resources: read.resources)

        let authors = exth.strings(EXTH.author, codec: codec)
        let pdbName = file.pdb.name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        let title = [exth.string(EXTH.updatedTitle, codec: codec), header.fullName, converted.pageTitle,
                     pdbName.isEmpty ? nil : pdbName].compactMap { $0 }.first { !$0.isEmpty } ?? fallbackTitle
        let language = exth.string(EXTH.language, codec: codec) ?? converted.language
        var identifiers: [BookIdentifier] = []
        if let isbn = exth.string(EXTH.isbn, codec: codec) { identifiers.append(BookIdentifier(scheme: "ISBN", value: isbn)) }
        if let asin = exth.string(EXTH.asin, codec: codec) { identifiers.append(BookIdentifier(scheme: "ASIN", value: asin)) }
        let metadata = BookMetadata(title: title, authors: authors, language: language, identifiers: identifiers)

        let details = EPUBDetails(
            title: title, creators: authors.map { BookCreator(name: $0, role: "aut") },
            description: exth.string(EXTH.description, codec: codec)
                .map { EPUBMetadataReader.plainText(fromHTML: $0) }.flatMap(EPUBMetadataReader.nonEmpty),
            publisher: exth.string(EXTH.publisher, codec: codec),
            year: exth.string(EXTH.publishingDate, codec: codec).flatMap(EPUBMetadataReader.year(from:)),
            language: language, subjects: exth.strings(EXTH.subject, codec: codec),
            isbn: exth.string(EXTH.isbn, codec: codec).flatMap { EPUBMetadataReader.isbn(from: [("ISBN", $0)]) })
        let cover = coverPath.flatMap { path in
            read.resources.load(path).map {
                EPUBCover(data: $0, mediaType: FB2Binaries.mediaType(declared: "", data: $0), path: path, source: .metaCover)
            }
        }

        let book = ProcessedBook(metadata: metadata, documentHash: try identity.partialMD5(fileAt: url),
                                 metaHash: identity.metaHash(for: metadata), chapters: converted.chapters,
                                 totalCharacters: converted.totalCharacters, toc: converted.toc,
                                 tocSource: converted.toc == nil ? nil : converted.tocSource,
                                 images: converted.images.isEmpty ? nil : converted.images)
        return ImportedBook(book: book, format: format, details: details, cover: cover)
    }

    /// A PalmDOC (`TEXtREAd`) book: plain text, read like a TXT file; its title is the database name.
    func importPalmDOC(_ file: MOBIFile, url: URL, format: BookFormat, fallbackTitle: String) throws -> ImportedBook {
        let text = try MOBIText.read(file.pdb, header: file.first)
        let decoded = TextEncodingDetector.decode(Data(text))
        guard TextEncodingDetector.looksLikeText(decoded.text) else { throw BookImportError.damagedFile }
        let structure = PlainTextLayout.structure(decoded.text)
        guard !structure.chapters.isEmpty else { throw BookImportError.noText }
        let name = file.pdb.name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        let metadata = BookMetadata(title: name.isEmpty ? fallbackTitle : name, authors: [])
        let built = PlainTextImporter(identity: identity, xpointers: xpointers).build(structure)
        let book = ProcessedBook(metadata: metadata, documentHash: try identity.partialMD5(fileAt: url),
                                 metaHash: identity.metaHash(for: metadata), chapters: built.chapters,
                                 totalCharacters: built.totalCharacters, toc: built.toc,
                                 tocSource: built.toc == nil ? nil : .headings)
        return ImportedBook(book: book, format: format)
    }

    // MARK: - Conversion

    struct Converted {
        var chapters: [Chapter]
        var totalCharacters: Int
        var toc: [TOCEntry]?
        var tocSource: TOCSource
        var images: [BookImage]
        var pageTitle: String?
        var language: String?
    }

    func convert(_ content: MOBIContent, coverPath: String?, resources: MOBIResources) throws -> Converted {
        var placer = ImagePlacer(embedder: ImageEmbedder(preparer: imagePreparer, limits: imageLimits),
                                 coverPath: coverPath, coverIsGuessed: false) { resources.load($0) }
        var documents: [ExtractedDocument] = []
        var pageTitle: String?
        var language: String?
        var textSeen = false
        for doc in content.documents {
            let page = HTMLPage.extract(doc.html)
            if pageTitle == nil { pageTitle = page.title }
            if language == nil { language = page.language }
            var blocks = page.blocks
            var dropped: Set<Int> = []
            for (bi, raw) in blocks.enumerated() {
                guard let image = raw.image else { textSeen = true; continue }
                if let placed = placer.place(image, documentPath: doc.path, atBookStart: !textSeen) {
                    blocks[bi].placedImage = placed
                } else {
                    dropped.insert(bi)
                }
            }
            var anchors = page.anchors
            if !dropped.isEmpty { (blocks, anchors) = EPUBParser.dropping(dropped, from: blocks, anchors: anchors) }
            documents.append(ExtractedDocument(path: doc.path, blocks: blocks, anchors: anchors))
        }

        let resolution = NoteResolver.resolve(documents)
        var pieces: [HTMLLayout.Piece] = []
        var documentStarts: [Int] = []
        var blockPieces: [[Int]] = []  // per document: block index -> first piece at or after it
        for (d, doc) in documents.enumerated() {
            var hidden = resolution.hidden[d]
            if hidden.count >= doc.blocks.count { hidden = [] }
            documentStarts.append(pieces.count)
            var map: [Int] = []
            for (bi, raw) in doc.blocks.enumerated() {
                map.append(pieces.count)
                if hidden.contains(bi) { continue }
                pieces += HTMLLayout.pieces(of: raw, notes: resolution.notes[d][bi])
            }
            map.append(pieces.count)
            blockPieces.append(map)
        }
        guard pieces.contains(where: { !$0.text.isEmpty || $0.image != nil }) else { throw BookImportError.noText }

        // NCX entries, located among the pieces.
        let documentIndex = Dictionary(documents.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { a, _ in a })
        var marks: [(piece: Int, depth: Int, title: String)] = []
        for entry in content.toc {
            guard let d = documentIndex[entry.path] else { continue }
            var piece = documentStarts[d]
            if let fragment = entry.fragment, let anchor = documents[d].anchors[fragment] {
                piece = blockPieces[d][min(max(anchor.blockIndex, 0), blockPieces[d].count - 1)]
            }
            guard piece < pieces.count else { continue }
            marks.append((piece, entry.depth, entry.label))
        }
        let tocSource: TOCSource = marks.isEmpty ? .headings : .ncx

        var starts = Set(documentStarts.filter { $0 < pieces.count })
        starts.insert(0)
        let levels = HTMLLayout.chapterLevels(pieces)
        let headingMarks = pieces.enumerated().compactMap { (i, p) -> (piece: Int, depth: Int, title: String)? in
            guard let level = p.headingLevel, levels.contains(level), !p.isNote, !p.text.isEmpty else { return nil }
            return (i, level, p.text)
        }
        if !marks.isEmpty {
            let top = marks.map(\.depth).min() ?? 0
            for mark in marks where mark.depth == top { starts.insert(mark.piece) }
        } else if starts.count == 1 {
            // One flow of text without page breaks: chapters at the headings, as in an HTML page. Headings with
            // nothing but headings before them in the chapter stay together.
            var onlyHeadings = true
            for (i, p) in pieces.enumerated() {
                if let level = p.headingLevel, levels.contains(level), !p.isNote, !p.text.isEmpty, !onlyHeadings {
                    starts.insert(i)
                    onlyHeadings = true
                }
                if p.headingLevel == nil { onlyHeadings = false }
            }
        }
        if marks.isEmpty { marks = headingMarks }

        let bounds = starts.sorted()
        var chapters: [Chapter] = []
        var positionOf: [Int: BookPosition] = [:]
        var offset = 0
        for (ci, start) in bounds.enumerated() {
            let end = ci + 1 < bounds.count ? bounds[ci + 1] : pieces.count
            let spineIndex = ci + 1
            var blocks: [Block] = []
            for i in start..<end {
                let p = pieces[i]
                positionOf[i] = BookPosition(chapterIndex: ci, blockIndex: blocks.count)
                blocks.append(Block(text: p.text, style: p.style, spans: p.spans,
                                    xpointer: xpointers.xpointer(spineIndex: spineIndex, path: p.path,
                                                                 textOffset: p.image == nil ? 0 : nil),
                                    globalOffset: offset, notes: p.notes, image: p.image))
                offset += p.text.count
            }
            let title = marks.first { (start..<end).contains($0.piece) }?.title
                ?? pieces[start..<end].first { $0.headingLevel != nil && !$0.isNote && !$0.text.isEmpty }?.text
            chapters.append(Chapter(spineIndex: spineIndex, title: title.map(HTMLPage.collapsed), blocks: blocks))
        }

        var toc: [TOCEntry] = []
        let top = marks.map(\.depth).min() ?? 0
        var previousDepth = -1
        for mark in marks {
            guard let position = positionOf[mark.piece] else { continue }
            let depth = min(max(mark.depth - top, 0), previousDepth + 1)
            toc.append(TOCEntry(title: TOCBuilder.label(mark.title), depth: depth, position: position))
            previousDepth = depth
        }
        return Converted(chapters: chapters, totalCharacters: offset, toc: toc.isEmpty ? nil : toc,
                         tocSource: tocSource, images: placer.embedder.images, pageTitle: pageTitle, language: language)
    }
}

/// The image records of a book, as the paths the rewritten markup uses (`res/<n>.<ext>`, n counted from 1 from the
/// header's first image record).
struct MOBIResources {
    let pdb: PalmDatabase
    /// The record of resource 1, nil when the book has none.
    let base: Int?

    static let extensions = ["image/jpeg": "jpg", "image/png": "png", "image/gif": "gif"]

    /// The path of resource `n`, nil when it is not a JPEG, PNG or GIF picture.
    func path(_ n: Int) -> String? {
        guard let data = record(n) else { return nil }
        guard let ext = Self.extensions[FB2Binaries.mediaType(declared: "", data: Data(data.prefix(16)))] else { return nil }
        return "res/\(n).\(ext)"
    }

    func load(_ path: String) -> Data? {
        guard path.hasPrefix("res/"), let n = Int(path.dropFirst(4).prefix { $0.isNumber }), let bytes = record(n) else {
            return nil
        }
        return Data(bytes)
    }

    private func record(_ n: Int) -> ArraySlice<UInt8>? {
        guard let base, n >= 1, n < 100_000 else { return nil }
        let r = pdb.record(base + n - 1)
        return r.isEmpty ? nil : r
    }
}

/// A Mobipocket / Kindle / PalmDOC file: its database and the headers of its parts.
struct MOBIFile {
    let pdb: PalmDatabase
    let isPalmDOC: Bool
    /// Record 0's header (the KF8 header in a KF8-only file).
    let first: MOBIHeader
    /// The KF8 header: `first` in a KF8-only file, the one after BOUNDARY in a combined file.
    let kf8: MOBIHeader?

    init(_ bytes: [UInt8]) throws {
        pdb = try PalmDatabase(bytes)
        switch pdb.ident {
        case "BOOKMOBI": isPalmDOC = false
        case "TEXtREAd": isPalmDOC = true
        default: throw BookImportError.unrecognizedFormat
        }
        first = try MOBIHeader(pdb.record(0), recordIndex: 0, isPalmDOC: isPalmDOC)
        guard isPalmDOC || first.isMOBI else { throw BookImportError.damagedFile }
        if first.encryption != 0 { throw BookImportError.drmProtected }
        if Bytes.has(pdb.record(1), "%MOP", at: pdb.record(1).startIndex) { throw BookImportError.unsupportedFormat(.printReplica) }
        if first.isKF8 {
            kf8 = first
        } else if !isPalmDOC, let boundary = Self.boundary(pdb, header: first),
                  let header = try? MOBIHeader(pdb.record(boundary + 1), recordIndex: boundary + 1, isPalmDOC: false),
                  header.isKF8 {
            if header.encryption != 0 { throw BookImportError.drmProtected }
            kf8 = header
        } else {
            kf8 = nil
        }
    }

    /// The BOUNDARY record of a combined file: the one before the record EXTH 121 names, else an 8-byte record
    /// that says BOUNDARY.
    static func boundary(_ pdb: PalmDatabase, header: MOBIHeader) -> Int? {
        func isBoundary(_ i: Int) -> Bool {
            let r = pdb.record(i)
            return r.count >= 8 && Bytes.has(r, "BOUNDARY", at: r.startIndex)
        }
        if let k = header.exth.number(EXTH.kf8Boundary).map(Int.init), k >= 1, k < pdb.count, isBoundary(k - 1) {
            return k - 1
        }
        return (1..<pdb.count).first { pdb.record($0).count == 8 && isBoundary($0) }
    }

    var isCombined: Bool { kf8 != nil && !first.isKF8 }

    /// The book's documents and TOC, the header they were read with and its resources: KF8 when there is one
    /// (a combined file falls back to its KF7 part when its KF8 part cannot be read), else KF7.
    func content() throws -> (content: MOBIContent, header: MOBIHeader, resources: MOBIResources) {
        if let kf8 {
            do {
                return try read(kf8)
            } catch let error as BookImportError where isCombined && error != .fileTooLarge {
                // The KF7 part below.
            }
        }
        return try read(first)
    }

    private func read(_ header: MOBIHeader) throws -> (content: MOBIContent, header: MOBIHeader, resources: MOBIResources) {
        let text = try MOBIText.read(pdb, header: header)
        var base = header.absolute(header.firstImage, in: pdb)
        if base == nil, header.isKF8, isCombined { base = first.absolute(first.firstImage, in: pdb) }
        let resources = MOBIResources(pdb: pdb, base: base)
        let ncx = MOBINCXEntry.read(pdb, at: header.absolute(header.ncxIndex, in: pdb), codec: header.codec)
        let content = header.isKF8
            ? try MOBIMarkup.kf8(text, header: header, pdb: pdb, ncx: ncx, resourcePath: resources.path)
            : MOBIMarkup.kf7(text, codec: header.codec, ncx: ncx, resourcePath: resources.path)
        return (content, header, resources)
    }
}
