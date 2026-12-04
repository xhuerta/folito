import Foundation

public enum EPUBError: Error, Equatable {
    case notImplemented
    case invalidArchive
    case missingContainer
    case missingPackageDocument
    case malformedXML(String)
    case emptySpine
    /// A resource referenced by the package is not in the archive.
    case missingResource(String)
    /// A ZIP entry declares (or expands to) more than the allowed size.
    case entryTooLarge(String)
    /// The sum of all decompressed entries read exceeds the budget (zip bomb with many medium entries).
    case archiveTooLarge
}

/// Turns an EPUB file into a `ProcessedBook` (metadata, hashes, chapters, blocks with XPointers).
public protocol EPUBParsing: Sendable {
    func process(epubAt url: URL) throws -> ProcessedBook
}

/// Parses EPUB 2/3 files.
///
/// Decisions:
/// - `DocFragment[N]` numbering counts every `<itemref>` of the spine that resolves to a manifest item
///   (including `linear="no"` ones and non-XHTML items such as SVG covers), like crengine does.
/// - `linear="no"` items are kept and rendered as ordinary chapters.
/// - Spine items that are not XHTML, are missing from the archive, or contain no text produce no `Chapter`;
///   `Chapter.spineIndex` still carries the original position.
/// - Malformed XHTML is parsed leniently rather than rejected.
/// - The table of contents (`ProcessedBook.toc`) is built separately from the spine chapters, see `TOCBuilder`.
/// - Images in the text (#71) become image blocks with empty text; decoration and the repeated cover are left
///   out, and the pictures are resized with `imagePreparer` within `imageLimits` (`ProcessedBook.images`). Their
///   XPointer names the element (no `text()` step). A document holding only images is a chapter now.
public struct EPUBParser: EPUBParsing {
    private let identity: DocumentIdentifying
    private let xpointers: XPointerGenerating
    private let imagePreparer: ImagePreparing
    private let imageLimits: ImageLimits
    /// KEPUB (#162): drop Kobo's `koboSpan` wrappers and column `div`s while reading the text.
    private var stripsKoboMarkup = false

    /// ImageIO where it exists (the apps), otherwise pictures pass through only when already small enough.
    public static var defaultImagePreparer: ImagePreparing {
#if canImport(ImageIO) && canImport(CoreGraphics)
        ImageIOImagePreparer()
#else
        PassthroughImagePreparer()
#endif
    }

    public init(identity: DocumentIdentifying = DocumentIdentity(),
                xpointers: XPointerGenerating = XPointerGenerator(),
                imagePreparer: ImagePreparing = EPUBParser.defaultImagePreparer,
                imageLimits: ImageLimits = .watch) {
        self.identity = identity
        self.xpointers = xpointers
        self.imagePreparer = imagePreparer
        self.imageLimits = imageLimits
    }

    /// The same parser for KEPUB files: Kobo's markup is left out, so the book reads (and its XPointers match)
    /// like the EPUB the KEPUB was made from.
    public func strippingKoboMarkup() -> EPUBParser {
        var copy = self
        copy.stripsKoboMarkup = true
        return copy
    }

    public func process(epubAt url: URL) throws -> ProcessedBook {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw EPUBError.invalidArchive
        }
        let zip = try ZipReader(url: url)

        let (opfPath, opfRoot) = try Self.packageDocument(in: zip)
        let package = try Self.parsePackage(opfRoot, opfPath: opfPath,
                                            fallbackTitle: url.deletingPathExtension().lastPathComponent)
        guard !package.spine.isEmpty else { throw EPUBError.emptySpine }

        let titles = Self.chapterTitles(package: package, zip: zip)
        let navTOC = TOCBuilder.navEntries(package: package, zip: zip)
        let ncxTOC = TOCBuilder.ncxEntries(package: package, zip: zip)

        var spineIndexByPath: [String: Int] = [:]
        for (i, item) in package.spine.enumerated() where spineIndexByPath[item.path] == nil {
            spineIndexByPath[item.path] = i + 1
        }
        // Images in the text (#71). The cover is left out where it is repeated (everywhere when the package names it,
        // on the first page only when it was guessed from that page).
        let cover = EPUBMetadataReader.findCover(root: opfRoot, package: package, opfPath: opfPath, zip: zip)
        var mediaTypes: [String: String] = [:]
        for item in package.manifest.values { mediaTypes[item.path] = item.mediaType }
        var imageReadsStopped = false
        var placer = ImagePlacer(embedder: ImageEmbedder(preparer: imagePreparer, limits: imageLimits),
                                 coverPath: cover?.path, coverIsGuessed: cover?.source == .firstSpineItem,
                                 mediaTypes: mediaTypes) { path in
            // A picture that cannot be read leaves its alt text; past the archive's read budget no more are read.
            guard !imageReadsStopped, zip.contains(path) else { return nil }
            do { return try zip.data(at: path) }
            catch EPUBError.archiveTooLarge { imageReadsStopped = true; return nil }
            catch { return nil }
        }

        // Every document is read first: a note reference may point at an endnote in a later document (#66).
        var documents: [ExtractedDocument] = []
        var documentSpineIndex: [Int] = []
        for (i, item) in package.spine.enumerated() {
            guard Self.isXHTML(item), zip.contains(item.path) else { continue }
            let data: Data
            do { data = try zip.data(at: item.path) }
            catch EPUBError.archiveTooLarge { throw EPUBError.archiveTooLarge }
            catch { continue }  // unreadable or oversized single chapter: skip it
            var extracted = BlockExtractor.extractLocatingAllIDs(from: data, stripsKoboMarkup: stripsKoboMarkup)
            var dropped: Set<Int> = []
            var textSeen = !documents.isEmpty
            for (bi, raw) in extracted.blocks.enumerated() {
                guard let image = raw.image else { textSeen = true; continue }
                if let placed = placer.place(image, documentPath: item.path, atBookStart: !textSeen) {
                    extracted.blocks[bi].placedImage = placed
                } else {
                    dropped.insert(bi)
                }
            }
            if !dropped.isEmpty {
                extracted = Self.dropping(dropped, from: extracted.blocks, anchors: extracted.anchors)
            }
            guard !extracted.blocks.isEmpty else { continue }
            documents.append(ExtractedDocument(path: item.path, blocks: extracted.blocks, anchors: extracted.anchors))
            documentSpineIndex.append(i + 1)
        }
        let resolution = NoteResolver.resolve(documents)

        var chapters: [Chapter] = []
        var anchors: [[String: AnchorTarget]] = []
        var offset = 0
        for (di, document) in documents.enumerated() {
            let spineIndex = documentSpineIndex[di]
            let raw = document.blocks
            // Aside notes shown as popups leave the text flow, unless nothing else would remain.
            var hidden = resolution.hidden[di]
            if hidden.count >= raw.count { hidden = [] }
            let noteRefs = resolution.notes[di]
            var blocks: [Block] = []
            blocks.reserveCapacity(raw.count - hidden.count)
            // New index of every raw block (a hidden block maps to the next kept one), for the TOC anchors.
            var keptIndex: [Int] = []
            keptIndex.reserveCapacity(raw.count + 1)
            for (bi, r) in raw.enumerated() {
                keptIndex.append(blocks.count)
                if hidden.contains(bi) { continue }
                blocks.append(Block(text: r.text, style: r.style, spans: r.spans,
                                    xpointer: xpointers.xpointer(spineIndex: spineIndex, path: r.path,
                                                                 textOffset: r.image == nil ? 0 : nil),
                                    globalOffset: offset, notes: noteRefs[bi], image: r.placedImage))
                offset += r.text.count
            }
            keptIndex.append(blocks.count)
            let title = titles[document.path] ?? blocks.first(where: { Self.isHeading($0.style) })?.text
            chapters.append(Chapter(spineIndex: spineIndex, title: title, blocks: blocks))
            if hidden.isEmpty {
                anchors.append(document.anchors)
            } else {
                anchors.append(document.anchors.mapValues { a in
                    let moved = hidden.contains(a.blockIndex)
                    let index = keptIndex[min(max(a.blockIndex, 0), raw.count)]
                    return AnchorTarget(blockIndex: index, characterOffset: moved ? 0 : a.characterOffset)
                })
            }
        }
        let toc = TOCBuilder.build(nav: navTOC, ncx: ncxTOC,
                                   context: .init(chapters: chapters, spineIndexByPath: spineIndexByPath, anchors: anchors))

        let documentHash = try identity.partialMD5(fileAt: url)
        return ProcessedBook(metadata: package.metadata, documentHash: documentHash,
                             metaHash: identity.metaHash(for: package.metadata),
                             chapters: chapters, totalCharacters: offset, toc: toc?.toc, tocSource: toc?.source,
                             images: placer.embedder.images.isEmpty ? nil : placer.embedder.images)
    }

    /// `blocks` without the blocks at `indices`; an anchor on a removed block moves to the start of the next one.
    static func dropping(_ indices: Set<Int>, from blocks: [RawBlock], anchors: [String: AnchorTarget])
        -> (blocks: [RawBlock], anchors: [String: AnchorTarget]) {
        var kept: [RawBlock] = []
        var newIndex: [Int] = []
        for (i, block) in blocks.enumerated() {
            newIndex.append(kept.count)
            if !indices.contains(i) { kept.append(block) }
        }
        newIndex.append(kept.count)
        let moved = anchors.mapValues { a -> AnchorTarget in
            let i = min(max(a.blockIndex, 0), blocks.count)
            return AnchorTarget(blockIndex: newIndex[i], characterOffset: indices.contains(i) ? 0 : a.characterOffset)
        }
        return (kept, moved)
    }

    // MARK: - Package document

    /// container.xml -> the package document's archive path and parsed tree.
    static func packageDocument(in zip: ZipReader) throws -> (path: String, root: XMLNode) {
        guard zip.contains("META-INF/container.xml") else { throw EPUBError.missingContainer }
        let container = try XMLTreeBuilder.parse(try zip.data(at: "META-INF/container.xml"), what: "container.xml")
        let rootfiles = container.descendants("rootfile")
        let rootfile = rootfiles.first { ($0.attributes["media-type"] ?? "").contains("opf") } ?? rootfiles.first
        guard let opfRaw = rootfile?.attributes["full-path"], let opfPath = ZipReader.normalize(Self.percentDecode(opfRaw)),
              zip.contains(opfPath) else { throw EPUBError.missingPackageDocument }
        return (opfPath, try XMLTreeBuilder.parse(try zip.data(at: opfPath), what: "package document"))
    }

    struct ManifestItem {
        var id: String
        var path: String
        var mediaType: String
        var properties: [String]
    }

    struct Package {
        var metadata: BookMetadata
        var manifest: [String: ManifestItem]
        var spine: [ManifestItem]
        var tocID: String?
    }

    static func parsePackage(_ root: XMLNode, opfPath: String, fallbackTitle: String) throws -> Package {
        guard root.name == "package" else { throw EPUBError.malformedXML("package document: unexpected root <\(root.name)>") }

        var title: String?
        var authors: [String] = []
        var language: String?
        var identifiers: [BookIdentifier] = []
        for md in root.children where md.name == "metadata" {
            for node in md.children {
                let value = node.trimmedText
                guard !value.isEmpty else { continue }
                switch node.name {
                case "title": if title == nil { title = value }
                case "creator": authors.append(value)
                case "language": if language == nil { language = value }
                case "identifier":
                    let scheme = node.attributes["opf:scheme"] ?? node.attributes["scheme"]
                    identifiers.append(BookIdentifier(scheme: scheme, value: value))
                default: break
                }
            }
        }
        let metadata = BookMetadata(title: title ?? fallbackTitle, authors: authors, language: language,
                                    identifiers: identifiers)

        var manifest: [String: ManifestItem] = [:]
        for item in root.descendants("item") {
            guard let id = item.attributes["id"], let href = item.attributes["href"],
                  let path = resolve(href, relativeTo: opfPath) else { continue }
            manifest[id] = ManifestItem(
                id: id, path: path, mediaType: (item.attributes["media-type"] ?? "").lowercased(),
                properties: (item.attributes["properties"] ?? "").split(separator: " ").map(String.init))
        }

        var spine: [ManifestItem] = []
        var tocID: String?
        if let spineNode = root.child("spine") {
            tocID = spineNode.attributes["toc"]
            for ref in spineNode.children where ref.name == "itemref" {
                if let id = ref.attributes["idref"], let item = manifest[id] { spine.append(item) }
            }
        }
        return Package(metadata: metadata, manifest: manifest, spine: spine, tocID: tocID)
    }

    static func isXHTML(_ item: ManifestItem) -> Bool {
        if item.mediaType == "application/xhtml+xml" || item.mediaType == "text/html" || item.mediaType == "application/x-dtbook+xml" {
            return true
        }
        let ext = (item.path as NSString).pathExtension.lowercased()
        return item.mediaType.isEmpty && ["xhtml", "html", "htm", "xml"].contains(ext)
    }

    static func isHeading(_ s: BlockStyle) -> Bool {
        switch s {
        case .heading1, .heading2, .heading3, .heading4, .heading5, .heading6: return true
        default: return false
        }
    }

    // MARK: - Table of contents (best effort)

    /// Maps a spine item's archive path to the first TOC label that points at it.
    static func chapterTitles(package: Package, zip: ZipReader) -> [String: String] {
        var titles: [String: String] = [:]
        func add(_ label: String, _ href: String, base: String) {
            guard !label.isEmpty, let path = resolve(href, relativeTo: base), titles[path] == nil else { return }
            titles[path] = label
        }
        // EPUB 3 navigation document
        if let navItem = package.manifest.values.first(where: { $0.properties.contains("nav") }),
           let data = try? zip.data(at: navItem.path), let root = try? XMLTreeBuilder.parse(data, what: "nav") {
            let navs = root.descendants("nav")
            let toc = navs.first { ($0.attributes["epub:type"] ?? $0.attributes["type"] ?? "").contains("toc") } ?? navs.first
            for a in toc?.descendants("a") ?? [] {
                if let href = a.attributes["href"] { add(a.trimmedText, href, base: navItem.path) }
            }
        }
        // EPUB 2 NCX
        let ncxItem = package.tocID.flatMap { package.manifest[$0] }
            ?? package.manifest.values.first(where: { $0.mediaType == "application/x-dtbncx+xml" })
        if let ncxItem, let data = try? zip.data(at: ncxItem.path),
           let root = try? XMLTreeBuilder.parse(data, what: "ncx") {
            for point in root.descendants("navpoint") {
                let label = point.child("navlabel")?.descendants("text").first?.trimmedText ?? ""
                if let src = point.child("content")?.attributes["src"] { add(label, src, base: ncxItem.path) }
            }
        }
        return titles
    }

    // MARK: - Paths

    static func percentDecode(_ s: String) -> String { s.removingPercentEncoding ?? s }

    /// Resolves `href` against the archive path of the referencing file. Returns nil for external or unsafe references.
    static func resolve(_ href: String, relativeTo basePath: String) -> String? {
        var ref = href
        if let i = ref.firstIndex(where: { $0 == "#" || $0 == "?" }) { ref = String(ref[..<i]) }
        guard !ref.isEmpty, !ref.contains("://"), !ref.lowercased().hasPrefix("data:"), !ref.lowercased().hasPrefix("mailto:")
        else { return nil }
        ref = percentDecode(ref)
        if ref.hasPrefix("/") { return ZipReader.normalize(String(ref.dropFirst())) }
        let dir = basePath.contains("/") ? String(basePath[..<basePath.lastIndex(of: "/")!]) : ""
        return ZipReader.normalize(dir.isEmpty ? ref : dir + "/" + ref)
    }
}
