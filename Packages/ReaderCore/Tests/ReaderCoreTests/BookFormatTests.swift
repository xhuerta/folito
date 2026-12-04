import XCTest
@testable import ReaderCore

/// Format detection, the single import entry point, KEPUB, TXT / TXTZ and OPDS format preference (#162).
/// Fixtures: Tests/Fixtures/Formats, written by scripts/make_fixtures.py (`build_formats`).
final class BookFormatTests: XCTestCase {
    static var dir: URL { EPUBTestSupport.fixturesDir.appendingPathComponent("Formats") }
    static func fixture(_ name: String) -> URL { dir.appendingPathComponent(name) }

    static var importer: BookImporter {
        BookImporter(importers: [EPUBImporter(parser: EPUBParser(identity: FakeIdentity())),
                                 PlainTextImporter(identity: FakeIdentity())])
    }

    static func importBook(_ name: String, as fileName: String? = nil) throws -> ImportedBook {
        try importer.importBook(at: fixture(name), fileName: fileName ?? name)
    }

    /// A copy of a fixture under another name (the extension is only a hint).
    func copy(_ name: String, as newName: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(newName)
        try FileManager.default.copyItem(at: Self.fixture(name), to: url)
        return url
    }

    func write(_ data: Data, as name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func texts(_ book: ProcessedBook) -> [[String]] { book.chapters.map { $0.blocks.map(\.text) } }

    func assertImportError(_ name: String, _ expected: BookImportError, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try Self.importBook(name), file: file, line: line) { error in
            XCTAssertEqual(error as? BookImportError, expected, "\(name): \(error)", file: file, line: line)
        }
    }

    // MARK: - Detection

    func testDetectsEveryFixtureByContent() {
        let expected: [String: DetectedFormat] = [
            "book.epub": .book(.epub), "book.kepub.epub": .book(.kepub), "fonts.epub": .book(.epub),
            "drm.epub": .drmProtected, "adept.epub": .drmProtected,
            "harbour-hardwrapped.txt": .book(.txt), "capitulos-cp1252-crlf.txt": .book(.txt),
            "chapitres-latin1.txt": .book(.txt), "chapitres-utf16le.txt": .book(.txt),
            "kapitel-utf16be.txt": .book(.txt), "capitolo-utf16le-nobom.txt": .book(.txt),
            "zh-chapters.txt": .book(.txt), "blank.txt": .book(.txt), "empty.txt": .empty,
            "keeper.txtz": .book(.txtz), "plain.txtz": .book(.txtz),
            "scan.pdf": .unsupported(.pdf), "book.mobi": .book(.mobi), "book.azw3": .book(.azw3),
            "scan.djvu": .unsupported(.djvu), "comic.cbz": .unsupported(.comic), "comic.cbr": .unsupported(.comic),
            "book.fb2": .book(.fb2), "page.html": .book(.html), "random.bin": .unknown,
        ]
        for (name, format) in expected {
            XCTAssertEqual(FormatDetector.detect(fileAt: Self.fixture(name)), format, name)
        }
    }

    func testExtensionIsOnlyAHint() throws {
        XCTAssertEqual(FormatDetector.detect(fileAt: try copy("book.epub", as: "book.txt")), .book(.epub))
        XCTAssertEqual(FormatDetector.detect(fileAt: try copy("harbour-hardwrapped.txt", as: "harbour.pdf")), .book(.txt))
        XCTAssertEqual(FormatDetector.detect(fileAt: try copy("scan.pdf", as: "scan.epub")), .unsupported(.pdf))
        XCTAssertEqual(FormatDetector.detect(fileAt: try copy("book.mobi", as: "book.txt")), .book(.mobi))
        // Kobo markup is found in the content, whatever the name.
        XCTAssertEqual(FormatDetector.detect(fileAt: try copy("book.kepub.epub", as: "book.epub")), .book(.kepub))
        // ... and the name alone also marks a KEPUB.
        XCTAssertEqual(FormatDetector.detect(fileAt: try copy("book.epub", as: "book.kepub")), .book(.kepub))
        // A file named .epub that is no ZIP is a damaged EPUB, not a text.
        XCTAssertEqual(FormatDetector.detect(fileAt: Self.fixture("not-a-zip.epub")), .book(.epub))
        // The detector is told the user's file name when the file itself is a temporary copy.
        XCTAssertEqual(FormatDetector.detect(fileAt: try copy("book.epub", as: "tmp1234"), fileName: "Book.kepub.epub"),
                       .book(.kepub))
    }

    func testFormatNamesAndMediaTypes() {
        XCTAssertEqual(BookFormat.fromFileName("A Book.kepub.epub"), .kepub)
        XCTAssertEqual(BookFormat.fromFileName("a.KEPUB"), .kepub)
        XCTAssertEqual(BookFormat.fromFileName("a.epub"), .epub)
        XCTAssertEqual(BookFormat.fromFileName("a.TXT"), .txt)
        XCTAssertEqual(BookFormat.fromFileName("a.txtz"), .txtz)
        XCTAssertNil(BookFormat.fromFileName("a.pdf"))
        XCTAssertEqual(BookFormat.fromMediaType("text/plain; charset=utf-8"), .txt)
        XCTAssertEqual(BookFormat.fromMediaType("Application/EPUB+zip"), .epub)
        XCTAssertEqual(BookFormat.fromMediaType("application/kepub+zip"), .kepub)
        XCTAssertEqual(BookFormat.fromMediaType("application/x-mobipocket-ebook"), .mobi)
        XCTAssertEqual(BookFormat.fromMediaType("application/x-mobi8-ebook"), .azw3)
        XCTAssertEqual(BookFormat.fromFileName("a.AZW3"), .azw3)
        XCTAssertEqual(BookFormat.fromFileName("a.prc"), .mobi)
        XCTAssertEqual(BookImporter.title(fromFileName: "Harbour.kepub.epub"), "Harbour")
        XCTAssertEqual(BookImporter.title(fromFileName: "Harbour.txt"), "Harbour")
        XCTAssertNil(BookImporter.title(fromFileName: ".txt"))
        XCTAssertEqual(BookImporter.supportedFormats, [.epub, .kepub, .txt, .txtz, .html, .htmlz, .fb2, .fbz, .mobi, .azw3])
    }

    // MARK: - Refused files

    func testUnsupportedFormatsAreRefusedClearly() {
        assertImportError("scan.pdf", .unsupportedFormat(.pdf))
        assertImportError("scan.djvu", .unsupportedFormat(.djvu))
        assertImportError("comic.cbz", .unsupportedFormat(.comic))
        assertImportError("comic.cbr", .unsupportedFormat(.comic))
        XCTAssertTrue(UnsupportedBookFormat.pdf.isFixedLayout)
        XCTAssertFalse(UnsupportedBookFormat.mobi.isFixedLayout)
        XCTAssertTrue(UnsupportedBookFormat.printReplica.isFixedLayout)
    }

    func testRecognizedFormatsWithoutAnImporterAreRefused() {
        assertImportError("book.fb2", .formatNotImportable(.fb2))
        assertImportError("page.html", .formatNotImportable(.html))
        assertImportError("book.mobi", .formatNotImportable(.mobi))
    }

    func testDRMIsRefusedButFontObfuscationIsNot() throws {
        assertImportError("drm.epub", .drmProtected)
        assertImportError("adept.epub", .drmProtected)
        XCTAssertEqual(try Self.importBook("fonts.epub").book.chapters.count, 2)
    }

    func testEmptyBinaryAndDamagedFiles() throws {
        assertImportError("empty.txt", .emptyFile)
        assertImportError("blank.txt", .noText)
        assertImportError("random.bin", .unrecognizedFormat)
        XCTAssertThrowsError(try Self.importer.importBook(at: try copy("random.bin", as: "random.txt"), fileName: "random.txt")) {
            XCTAssertEqual($0 as? BookImportError, .unrecognizedFormat)
        }
        assertImportError("truncated.txtz", .damagedFile)
        XCTAssertThrowsError(try Self.importBook("not-a-zip.epub")) { XCTAssertEqual($0 as? EPUBError, .invalidArchive) }
        XCTAssertThrowsError(try Self.importer.importBook(at: Self.dir.appendingPathComponent("missing.txt"), fileName: nil))
        XCTAssertThrowsError(try Self.importer.importBook(at: Self.dir, fileName: nil))
    }

    /// Truncated and byte-flipped copies of every importable fixture either import or throw; nothing crashes or hangs.
    func testMalformedCopiesNeverCrash() throws {
        for name in ["book.kepub.epub", "keeper.txtz", "harbour-hardwrapped.txt", "kapitel-utf16be.txt", "scan.pdf"] {
            let data = try Data(contentsOf: Self.fixture(name))
            var variants: [Data] = [1, 2, 3, 7, 16, 61, 100, 500].filter { $0 < data.count }.map { data.prefix($0) }
            variants += stride(from: 0, to: data.count, by: max(1, data.count / 12)).map { i -> Data in
                var copy = data
                copy[i] ^= 0xA5
                return copy
            }
            for (i, variant) in variants.enumerated() {
                let url = try write(variant, as: "\(i)-" + name)
                _ = try? Self.importer.importBook(at: url, fileName: name)
            }
        }
    }

    // MARK: - EPUB and KEPUB

    func testEPUBGoesThroughTheImporterWithItsDetailsAndCover() throws {
        let imported = try BookImporter(importers: [EPUBImporter(parser: EPUBParser(identity: FakeIdentity()))])
            .importBook(at: EPUBTestSupport.fixture("cover_epub3"), fileName: "cover_epub3.epub")
        XCTAssertEqual(imported.format, .epub)
        XCTAssertNotNil(imported.cover)
        XCTAssertNotNil(imported.details)
        XCTAssertEqual(imported.book, try EPUBParser(identity: FakeIdentity()).process(epubAt: EPUBTestSupport.fixture("cover_epub3")))
    }

    func testKEPUBReadsLikeTheSameEPUB() throws {
        let epub = try Self.importBook("book.epub")
        let kepub = try Self.importBook("book.kepub.epub")
        XCTAssertEqual(kepub.format, .kepub)
        XCTAssertEqual(kepub.book.chapters, epub.book.chapters, "text, styles, spans and XPointers")
        XCTAssertEqual(kepub.book.toc, epub.book.toc)
        XCTAssertEqual(kepub.book.totalCharacters, epub.book.totalCharacters)
        XCTAssertEqual(texts(kepub.book), [["One", "The harbour was quiet that morning.", "Gulls waited on the wall."],
                                           ["Two", "Rain came in from the west.", "The Storm", "The boats pulled at their ropes."]])
        // XPointers name the EPUB's elements: no div or span steps from Kobo's markup.
        XCTAssertFalse(kepub.book.chapters.flatMap(\.blocks).contains { $0.xpointer.contains("div") || $0.xpointer.contains("span") })
        // Word lookup sees "Gulls", not "Gu" + "lls".
        let words = WordTokenizer.tokens(in: kepub.book.chapters[0].blocks[2].text).map(\.text)
        XCTAssertEqual(words.first, "Gulls")
        XCTAssertEqual(kepub.book.chapters[0].blocks[1].spans.count, 1, "the <em> inside a koboSpan is kept")
    }

    func testKoboFilterOnlyTouchesKoboMarkup() {
        XCTAssertTrue(KoboMarkupFilter<XMLTreeBuilder>.isKoboMarkup("span", attributes: ["class": "koboSpan", "id": "kobo.1.1"]))
        XCTAssertTrue(KoboMarkupFilter<XMLTreeBuilder>.isKoboMarkup("span", attributes: ["id": "kobo.4.2"]))
        XCTAssertTrue(KoboMarkupFilter<XMLTreeBuilder>.isKoboMarkup("div", attributes: ["id": "book-inner"]))
        XCTAssertFalse(KoboMarkupFilter<XMLTreeBuilder>.isKoboMarkup("span", attributes: ["class": "smallcaps"]))
        XCTAssertFalse(KoboMarkupFilter<XMLTreeBuilder>.isKoboMarkup("div", attributes: ["id": "chapter-1"]))
        XCTAssertFalse(KoboMarkupFilter<XMLTreeBuilder>.isKoboMarkup("p", attributes: ["class": "koboSpan"]))
    }

    // MARK: - TXT

    func testHardWrappedTextWithChapterHeadings() throws {
        let imported = try Self.importBook("harbour-hardwrapped.txt")
        let book = imported.book
        XCTAssertEqual(imported.format, .txt)
        XCTAssertEqual(book.metadata.title, "The Small Harbour")
        XCTAssertEqual(book.metadata.authors, ["Ada Example"])
        XCTAssertEqual(book.tocSource, .headings)
        XCTAssertEqual(book.toc?.map(\.title), ["CHAPTER I. THE BOAT", "CHAPTER II. THE STORM", "CHAPTER III. THE RETURN"])
        XCTAssertEqual(book.toc?.map(\.position), [1, 2, 3].map { BookPosition(chapterIndex: $0, blockIndex: 0) })
        // Front matter, with the contents list kept as text, then one chapter per heading.
        XCTAssertEqual(book.chapters.count, 4)
        XCTAssertNil(book.chapters[0].title)
        XCTAssertTrue(texts(book)[0].contains("CHAPTER I. The Boat"))
        let first = book.chapters[1]
        XCTAssertEqual(first.blocks.map(\.style), [.heading2, .heading3, .paragraph, .paragraph])
        XCTAssertEqual(first.blocks[2].text, "The harbour was quiet that morning, and the boats lay still on water the colour of "
            + "slate. Old Tomas walked the length of the wall twice before he sat down on the iron bollard by the steps.")
        XCTAssertEqual(book.chapters.map(\.spineIndex), [1, 2, 3, 4])
        // Offsets add up, and every block's XPointer leads back to it.
        XCTAssertEqual(book.totalCharacters, book.chapters.flatMap(\.blocks).reduce(0) { $0 + $1.text.count })
        let resolver = XPointerResolver()
        for (ci, chapter) in book.chapters.enumerated() {
            for (bi, block) in chapter.blocks.enumerated() {
                XCTAssertEqual(resolver.resolve(block.xpointer, percentage: nil, in: book),
                               .position(BookPosition(chapterIndex: ci, blockIndex: bi), trimmedSteps: 0), block.xpointer)
            }
        }
        XCTAssertEqual(book.chapters[1].blocks[2].xpointer, "/body/DocFragment[2]/body/p/text().0")
    }

    func testEncodings() throws {
        func decoded(_ name: String) throws -> (String, TextEncoding) {
            TextEncodingDetector.decode(try Data(contentsOf: Self.fixture(name)))
        }
        XCTAssertEqual(try decoded("capitulos-cp1252-crlf.txt").1, .windows1252)
        XCTAssertEqual(try decoded("chapitres-latin1.txt").1, .latin1)
        XCTAssertEqual(try decoded("chapitres-utf16le.txt").1, .utf16LittleEndian)
        XCTAssertEqual(try decoded("kapitel-utf16be.txt").1, .utf16BigEndian)
        XCTAssertEqual(try decoded("capitolo-utf16le-nobom.txt").1, .utf16LittleEndian)
        XCTAssertEqual(try decoded("chapter-utf8bom.txt").1, .utf8)
        XCTAssertEqual(try decoded("zh-chapters.txt").1, .utf8)
        XCTAssertFalse(try decoded("chapter-utf8bom.txt").0.hasPrefix("\u{FEFF}"))

        let expectations: [(String, [String], String)] = [
            ("capitulos-cp1252-crlf.txt", ["Capítulo 1", "Capítulo 2"], "“Buenos días”, dijo la señora — y se marchó."),
            ("chapitres-latin1.txt", ["Chapitre premier", "Chapitre II"], "Le garçon était déjà là, près de la fenêtre."),
            ("chapitres-utf16le.txt", ["Chapitre premier", "Chapitre II"], "Il pensait à sa sœur."),
            ("kapitel-utf16be.txt", ["Kapitel 1", "Kapitel 2"], "Die Straße war leer und still."),
            ("capitolo-utf16le-nobom.txt", ["Capitolo 1", "Capitolo 2"], "La città dormiva ancora."),
            ("chapter-utf8bom.txt", ["Chapter 1", "Chapter 2"], "First words."),
            ("zh-chapters.txt", ["第一章 港口", "第二章 风暴"], "港口很安静。"),
            ("ja-chapters.txt", ["第1章", "第2章"], "港は静かだった。"),
        ]
        for (name, titles, sentence) in expectations {
            let book = try Self.importBook(name).book
            XCTAssertEqual(book.toc?.map(\.title), titles, name)
            XCTAssertEqual(book.chapters.compactMap(\.title), titles, name)
            XCTAssertTrue(texts(book).joined().contains(sentence), "\(name): \(texts(book))")
            XCTAssertFalse(texts(book).joined().contains { $0.contains("\r") }, name)
        }
    }

    func testRomanNumeralsAndCapitalsAsHeadings() throws {
        let roman = try Self.importBook("roman.txt").book
        XCTAssertEqual(roman.chapters.map(\.title), [nil, "I", "II", "III"])
        XCTAssertEqual(roman.toc?.count, 3)
        let caps = try Self.importBook("caps.txt").book
        XCTAssertEqual(caps.toc?.map(\.title), ["THE FIRST MORNING", "A LETTER ARRIVES", "THE LAST EVENING"])
    }

    func testTitleFromFileNameAndSingleChapter() throws {
        let book = try Self.importBook("no-headings.txt", as: "My Notes.txt").book
        XCTAssertEqual(book.metadata.title, "My Notes")
        XCTAssertEqual(book.metadata.authors, [])
        XCTAssertNil(book.toc)
        XCTAssertEqual(texts(book), [["Just a note.", "With two paragraphs, and no heading at all."]])
    }

    func testLongTextWithoutHeadingsIsCutIntoChaptersBySize() throws {
        let paragraph = String(repeating: "word ", count: 99) + "end."
        let text = (0..<300).map { "\($0) " + paragraph }.joined(separator: "\n\n")
        let url = try write(Data(text.utf8), as: "long.txt")
        let book = try Self.importer.importBook(at: url, fileName: "long.txt").book
        XCTAssertGreaterThan(book.chapters.count, 2)
        XCTAssertNil(book.toc)
        XCTAssertEqual(book.chapters.flatMap(\.blocks).count, 300)
        XCTAssertTrue(book.chapters.allSatisfy { $0.title == nil })
    }

    func testHugeSingleLine() throws {
        let sentence = "The sea was grey and the wind was cold. "
        let text = String(repeating: sentence, count: 50_000)  // 2 MB on one line
        let url = try write(Data(text.utf8), as: "huge.txt")
        let book = try Self.importer.importBook(at: url, fileName: "huge.txt").book
        let blocks = book.chapters.flatMap(\.blocks)
        XCTAssertGreaterThan(blocks.count, 100)
        XCTAssertTrue(blocks.allSatisfy { $0.text.count <= PlainTextLayout.maxParagraphLength })
        XCTAssertTrue(blocks.allSatisfy { $0.text.hasSuffix(".") }, "cut at sentence ends")
        XCTAssertEqual(blocks.map(\.text).joined(separator: " "), text.trimmingCharacters(in: .whitespaces))
    }

    func testHugeLineWithoutSpaces() {
        let text = String(repeating: "x", count: 10_000)
        let pieces = PlainTextLayout.split(text)
        XCTAssertEqual(pieces.map(\.count), [3000, 3000, 3000, 1000])
    }

    func testParagraphsWithoutBlankLines() {
        // One paragraph per line, not wrapped.
        XCTAssertEqual(PlainTextLayout.paragraphs("First line.\nSecond, a little longer, line.\nThird.").map(\.text),
                       ["First line.", "Second, a little longer, line.", "Third."])
        // Hard-wrapped with indented paragraph starts and no blank lines.
        let wrapped = """
            The first paragraph starts here and goes on for quite a while, so it
        is wrapped onto a second line that is about as long as the first line
        and ends here.
            The second paragraph also starts with an indentation and continues
        on the next line, which is long enough to count as a wrapped line too,
        well-known for it.
        """
        XCTAssertEqual(PlainTextLayout.paragraphs(wrapped).map(\.text), [
            "The first paragraph starts here and goes on for quite a while, so it is wrapped onto a second line that is "
                + "about as long as the first line and ends here.",
            "The second paragraph also starts with an indentation and continues on the next line, which is long enough "
                + "to count as a wrapped line too, well-known for it.",
        ])
        XCTAssertEqual(PlainTextLayout.paragraphs("a\r\nb\rc\n\u{0C}\nd").map(\.text), ["a", "b", "c", "d"])
        XCTAssertEqual(PlainTextLayout.paragraphs("  \n\t\n"), [])
    }

    func testHeadingHeuristics() {
        func level(_ s: String) -> Int? { PlainTextLayout.heading(Substring(s))?.level }
        func strong(_ s: String) -> Bool? { PlainTextLayout.heading(Substring(s))?.isStrong }
        for s in ["Chapter 1", "CHAPTER I", "Chapter XII. The End", "Chapter One", "Capítulo 3", "CAPÍTULO IV",
                  "Chapitre premier", "Kapitel 7", "Capitolo 2", "第一章", "第1章", "第十二回 风雨", "IV", "XII.",
                  "Prologue", "Epílogo"] {
            XCTAssertEqual(level(s), 2, s)
            XCTAssertEqual(strong(s), true, s)
        }
        for s in ["Part One", "BOOK II", "Livre premier", "第三卷"] { XCTAssertEqual(level(s), 1, s) }
        XCTAssertEqual(strong("THE LONG NIGHT"), false)
        XCTAssertEqual(strong("IIII"), false, "not a roman numeral; only a line in capitals")
        for s in ["Chapter", "The chapter was long.", "I think so.", "MIX it up", "Chapter 3, they said,",
                  "A", "OK", String(repeating: "Chapter 1 ", count: 10), "第一", "chapters 1"] {
            XCTAssertNil(PlainTextLayout.heading(Substring(s)), s)
        }
    }

    func testTableOfContentsRunsAreNotHeadings() {
        let text = ["Contents", "", "Chapter 1", "Chapter 2", "Chapter 3", "", "Chapter 1", "", "Text one.", "",
                    "Chapter 2", "", "Text two.", "", "Chapter 3", "", "Text three."].joined(separator: "\n")
        let structure = PlainTextLayout.structure(text)
        XCTAssertEqual(structure.chapters.map(\.title), [nil, "Chapter 1", "Chapter 2", "Chapter 3"])
        XCTAssertEqual(structure.chapters[0].paragraphs.map(\.text), ["Contents", "Chapter 1", "Chapter 2", "Chapter 3"])
    }

    func testShoutingTextHasNoCapitalHeadings() {
        let text = (0..<10).map { "LINE NUMBER \($0) IS LOUD" }.joined(separator: "\n\n")
        XCTAssertEqual(PlainTextLayout.structure(text).chapters.count, 1)
    }

    // MARK: - TXTZ

    func testTXTZWithMetadataAndCover() throws {
        let imported = try Self.importBook("keeper.txtz")
        XCTAssertEqual(imported.format, .txtz)
        XCTAssertEqual(imported.book.metadata.title, "The Lighthouse Keeper")
        XCTAssertEqual(imported.book.metadata.authors, ["Ada Example"])
        XCTAssertEqual(imported.book.metadata.language, "en")
        XCTAssertEqual(imported.details?.series, BookSeries(name: "Coast", index: 2))
        XCTAssertEqual(imported.details?.description, "A short book about a lighthouse.")
        XCTAssertEqual(imported.cover?.mediaType, "image/png")
        XCTAssertEqual(imported.book.toc?.map(\.title), ["Chapter 1", "Chapter 2"])
        XCTAssertEqual(imported.book.metaHash, "meta:The Lighthouse Keeper")
    }

    func testTXTZWithoutMetadataTakesTheFileName() throws {
        let imported = try Self.importBook("plain.txtz", as: "Small Boat.txtz")
        XCTAssertEqual(imported.book.metadata.title, "Small Boat")
        XCTAssertNil(imported.details)
        XCTAssertNil(imported.cover)
        XCTAssertEqual(texts(imported.book), [["Once there was a small boat.", "It sailed home."]])
    }

    func testRealIdentityHashesTheFile() throws {
        let url = Self.fixture("no-headings.txt")
        let book = try BookImporter().importBook(at: url, fileName: "no-headings.txt").book
        XCTAssertEqual(book.documentHash, try DocumentIdentity().partialMD5(fileAt: url))
        XCTAssertEqual(book.formatVersion, ProcessedBook.currentFormatVersion)
        // It encodes and decodes like any book (the watch reads the same JSON).
        XCTAssertEqual(try JSONDecoder().decode(ProcessedBook.self, from: try JSONEncoder().encode(book)), book)
    }

    // MARK: - OPDS

    func testOPDSPrefersSupportedFormatsInOrder() throws {
        func link(_ type: String, rel: String = "http://opds-spec.org/acquisition", indirect: [String] = []) -> OPDSLink {
            OPDSLink(url: URL(string: "https://example.com/" + type.replacingOccurrences(of: "/", with: "_"))!,
                     rel: rel, type: type, indirectTypes: indirect)
        }
        let epub = link("application/epub+zip"), kepub = link("application/kepub+zip"), txt = link("text/plain; charset=utf-8")
        let mobi = link("application/x-mobipocket-ebook"), pdf = link("application/pdf"), fb2 = link("application/x-fictionbook+xml")
        let azw3 = link("application/x-mobi8-ebook"), html = link("text/html")
        XCTAssertEqual(OPDSAcquisitionPolicy.preferredDownload(in: [txt, kepub, mobi, epub]), epub)
        XCTAssertEqual(OPDSAcquisitionPolicy.preferredDownload(in: [txt, mobi, kepub]), kepub)
        // EPUB > KEPUB > AZW3 > MOBI > FB2 > HTML > TXT (#162).
        XCTAssertEqual(OPDSAcquisitionPolicy.preferredDownload(in: [txt, html, fb2, mobi, azw3]), azw3)
        XCTAssertEqual(OPDSAcquisitionPolicy.preferredDownload(in: [txt, html, fb2, mobi]), mobi)
        XCTAssertEqual(OPDSAcquisitionPolicy.preferredDownload(in: [pdf, txt, mobi]), mobi)
        XCTAssertEqual(OPDSAcquisitionPolicy.preferredDownload(in: [txt, html, fb2]), fb2, "FB2 is preferred over HTML and TXT")
        XCTAssertEqual(OPDSAcquisitionPolicy.preferredDownload(in: [txt, html]), html)
        XCTAssertEqual(OPDSAcquisitionPolicy.preferredDownload(in: [txt, fb2], supported: [.fb2, .txt]), fb2)
        XCTAssertEqual(OPDSAcquisitionPolicy.preferredDownload(in: [txt, mobi], supported: [.epub, .txt]), txt)
        XCTAssertNil(OPDSAcquisitionPolicy.preferredDownload(in: [pdf]))
        // Licences, loans and purchases stay out, whatever the format.
        XCTAssertEqual(OPDSAcquisitionPolicy.preferredDownload(in: [
            link("application/epub+zip", indirect: ["application/vnd.adobe.adept+xml"]),
            link("application/epub+zip", rel: "http://opds-spec.org/acquisition/buy"), txt]), txt)
        XCTAssertEqual(OPDSAcquisitionPolicy.format(of: kepub), .kepub)
        let entry = OPDSEntry(id: "x", title: "X", acquisitions: [pdf, txt])
        XCTAssertNil(entry.epubLink)
        XCTAssertEqual(entry.downloadLink, txt)
    }
}
