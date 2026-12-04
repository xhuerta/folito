import XCTest
@testable import ReaderCore

/// FB2 and FBZ import (#162): encodings, description, cover, sections and TOC, text elements, pictures, notes,
/// FBZ and bad input. Fixtures: Tests/Fixtures/FB2, written by scripts/make_fb2_fixtures.py (all self-made).
final class FB2ImportTests: XCTestCase {
    static var dir: URL { EPUBTestSupport.fixturesDir.appendingPathComponent("FB2") }
    static func fixture(_ name: String) -> URL { dir.appendingPathComponent(name) }

    static func importer(xpointers: XPointerGenerating = FakeXPointers()) -> BookImporter {
        BookImporter(importers: [FB2Importer(identity: FakeIdentity(), xpointers: xpointers,
                                             imagePreparer: PassthroughImagePreparer())])
    }

    static func importBook(_ name: String, as fileName: String? = nil) throws -> ImportedBook {
        try importer().importBook(at: fixture(name), fileName: fileName ?? name)
    }

    func texts(_ book: ProcessedBook) -> [[String]] { book.chapters.map { $0.blocks.map(\.text) } }

    func write(_ data: Data, as name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    // MARK: - Detection and registration

    func testDetectionAndStandardRegistration() {
        let expected: [String: DetectedFormat] = [
            "harbour.fb2": .book(.fb2), "mayak-cp1251.fb2": .book(.fb2), "mayak-koi8r.fb2": .book(.fb2),
            "mayak-nodecl.fb2": .book(.fb2), "malformed.fb2": .book(.fb2), "harbour.fbz": .book(.fbz),
            "harbour.fb2.zip": .book(.fbz), "truncated.fbz": .book(.fbz),
        ]
        for (name, format) in expected {
            XCTAssertEqual(FormatDetector.detect(fileAt: Self.fixture(name), fileName: name), format, name)
        }
        XCTAssertTrue(BookImporter.supportedFormats.isSuperset(of: [.fb2, .fbz]))
        XCTAssertEqual(BookImporter.standardImporters.filter { $0.formats.contains(.fb2) }.count, 1)
    }

    // MARK: - Description

    func testMetadataSeriesAnnotationAndCover() throws {
        let imported = try Self.importBook("harbour.fb2")
        XCTAssertEqual(imported.format, .fb2)
        let metadata = imported.book.metadata
        XCTAssertEqual(metadata.title, "The Harbour Keeper")
        XCTAssertEqual(metadata.authors, ["Ada Lovelace Example", "Quill"])
        XCTAssertEqual(metadata.language, "en")
        XCTAssertEqual(metadata.identifiers, [BookIdentifier(scheme: "ISBN", value: "9780306406157"),
                                              BookIdentifier(scheme: "FB2", value: "harbour-keeper-1")])
        let details = try XCTUnwrap(imported.details)
        XCTAssertEqual(details.creators.first, BookCreator(name: "Ada Lovelace Example", fileAs: "Example, Ada Lovelace", role: "aut"))
        XCTAssertEqual(details.creators.last, BookCreator(name: "Tom Turner", fileAs: "Turner, Tom", role: "trl"))
        XCTAssertEqual(details.authors, ["Ada Lovelace Example", "Quill"])
        XCTAssertEqual(details.series, BookSeries(name: "Harbour Tales", index: 2))
        XCTAssertEqual(details.description, "A keeper and a lighthouse.\n\nSecond paragraph.")
        XCTAssertEqual(details.publisher, "Example Press")
        XCTAssertEqual(details.year, 2020)
        XCTAssertEqual(details.isbn, "9780306406157")

        let cover = try XCTUnwrap(imported.cover)
        XCTAssertEqual(cover.mediaType, "image/png")
        XCTAssertEqual(ImageHeader.pixelSize(of: cover.data), PixelSize(width: 120, height: 180))
        XCTAssertTrue(cover.isRaster)
        // The cover is not repeated at the start of the text.
        XCTAssertEqual(imported.book.chapters[0].blocks.first?.text, "The Harbour Keeper")
        XCTAssertFalse(imported.book.chapters.flatMap(\.blocks).contains { $0.image != nil && $0.image?.width == 120 })
    }

    func testMissingDescriptionFallsBackToTheFileName() throws {
        let imported = try Self.importBook("no-description.fb2", as: "Some Book.fb2")
        XCTAssertEqual(imported.book.metadata.title, "Some Book")
        XCTAssertEqual(imported.book.metadata.authors, [])
        XCTAssertNil(imported.cover)
        XCTAssertEqual(texts(imported.book), [["Only text."]])
        XCTAssertEqual(FB2Importer.title(fromFileName: "Harbour.fb2.zip"), "Harbour")
        XCTAssertEqual(FB2Importer.title(fromFileName: "Harbour.FBZ"), "Harbour")
    }

    // MARK: - Encodings

    func testWindows1251KOI8AndUndeclaredEncodings() throws {
        for name in ["mayak-cp1251.fb2", "mayak-koi8r.fb2", "mayak-nodecl.fb2", "mayak-mislabelled.fb2"] {
            let imported = try Self.importBook(name)
            XCTAssertEqual(imported.book.metadata.title, "Маяк", name)
            XCTAssertEqual(imported.book.metadata.authors, ["Анна Пример"], name)
            XCTAssertEqual(imported.book.metadata.language, "ru", name)
            XCTAssertEqual(imported.details?.series, BookSeries(name: "Морские рассказы", index: 1), name)
            XCTAssertEqual(texts(imported.book), [
                ["Глава первая", "Ночь была тихой.1 Смотритель зажёг огонь."],
                ["Глава вторая", "Утром пришёл корабль."],
            ], name)
            XCTAssertEqual(imported.book.chapters[0].blocks[1].notes?.first?.text, "Примечание о ночи.", name)
        }
    }

    func testEncodingDeclarationAndFallbacks() {
        XCTAssertEqual(FB2Encoding.declaredEncoding(Array("<?xml version=\"1.0\" encoding='Windows-1251'?><a/>".utf8)),
                       "windows-1251")
        XCTAssertNil(FB2Encoding.declaredEncoding(Array("<FictionBook/>".utf8)))
        // Invalid UTF-8 in Latin text stays Windows-1252; a UTF-8 BOM wins over the declaration.
        // "café crème naïve déjà" in Windows-1252.
        let latin = Data("<?xml version=\"1.0\"?><p>".utf8)
            + "café crème naïve déjà".data(using: .isoLatin1)! + Data("</p>".utf8)
        XCTAssertEqual(FB2Encoding.decode(latin).encoding, "windows-1252")
        XCTAssertTrue(FB2Encoding.decode(latin).text.contains("café crème naïve déjà"))
        let bom = Data([0xEF, 0xBB, 0xBF] + Array("<?xml version=\"1.0\" encoding=\"windows-1251\"?><p>я</p>".utf8))
        XCTAssertTrue(FB2Encoding.decode(bom).text.contains("<p>я</p>"))
        XCTAssertEqual(FB2Encoding.cp1251.count, 128)
        XCTAssertEqual(FB2Encoding.koi8r.count, 128)
    }

    // MARK: - Structure and text

    func testSectionsMakeChaptersAndANestedTOC() throws {
        let book = try Self.importBook("harbour.fb2").book
        XCTAssertEqual(book.chapters.map(\.title), [nil, "Part One. Arrival", "Chapter 1", "Chapter 2", "The Storm", "Part Two"])
        XCTAssertEqual(book.chapters.map(\.spineIndex), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(book.tocSource, .headings)
        let toc = try XCTUnwrap(book.toc)
        XCTAssertEqual(toc.map(\.title), ["Part One. Arrival", "Chapter 1", "Chapter 2", "The Storm", "Part Two"])
        XCTAssertEqual(toc.map(\.depth), [0, 1, 1, 2, 0])
        XCTAssertEqual(toc.map { $0.position?.chapterIndex }, [1, 2, 3, 4, 5])
        // Book title (body title) and section titles are headings by depth.
        XCTAssertEqual(book.chapters[0].blocks.prefix(2).map(\.style), [.heading1, .heading1])
        XCTAssertEqual(book.chapters[1].blocks.map(\.style), [.heading2, .heading2])
        XCTAssertEqual(book.chapters[2].blocks[0].style, .heading3)
        XCTAssertEqual(book.chapters[4].blocks[0].style, .heading4)
        XCTAssertNotNil(TOCIndex(book: book))
        // Offsets add up.
        let all = book.chapters.flatMap(\.blocks)
        XCTAssertEqual(book.totalCharacters, all.reduce(0) { $0 + $1.text.count })
        var offset = 0
        for block in all { XCTAssertEqual(block.globalOffset, offset); offset += block.text.count }
    }

    func testTextElements() throws {
        let book = try Self.importBook("harbour.fb2").book
        let front = book.chapters[0].blocks
        // Epigraph and its author.
        XCTAssertEqual(front.suffix(2).map(\.text), ["The sea remembers.", "Old Saying"])
        XCTAssertEqual(front.suffix(2).map(\.style), [.quote, .quote])

        let chapter1 = book.chapters[2].blocks
        let first = chapter1[1]
        XCTAssertEqual(first.text, "The harbour was quiet and cold.[1]")
        XCTAssertEqual(first.spans, [StyleSpan(location: 16, length: 5, bold: false, italic: true),
                                     StyleSpan(location: 26, length: 4, bold: true, italic: false)])
        // `<empty-line/>` separates without a block; the subtitle is a heading; the citation is quoted.
        XCTAssertEqual(chapter1.map(\.text), ["Chapter 1", "The harbour was quiet and cold.[1]",
                                              "The keeper lit the lamp2 at dusk.", "", "* * *",
                                              "Keep the light burning.", "The Log"])
        XCTAssertEqual(chapter1[4].style, .heading4)
        XCTAssertEqual(chapter1[5].style, .quote)

        // A poem: its title, one block per stanza with the verses on lines of their own, its author.
        let chapter2 = book.chapters[3].blocks
        XCTAssertEqual(chapter2.map(\.text), ["Chapter 2", "Night Song", "The waves come in,\nthe waves go out,",
                                              "and the light turns about.", "The Keeper"])
        XCTAssertEqual(Array(chapter2.map(\.style).dropFirst(2)), [.quote, .quote, .quote])
        XCTAssertEqual(chapter2[3].spans, [StyleSpan(location: 14, length: 5, bold: false, italic: true)])
    }

    func testEveryXPointerResolvesBackToItsBlock() throws {
        let imported = try Self.importer(xpointers: XPointerGenerator()).importBook(at: Self.fixture("harbour.fb2"),
                                                                                    fileName: "harbour.fb2")
        let book = imported.book
        let resolver = XPointerResolver()
        for (ci, chapter) in book.chapters.enumerated() {
            for (bi, block) in chapter.blocks.enumerated() {
                XCTAssertTrue(block.xpointer.hasPrefix("/body/DocFragment[\(chapter.spineIndex)]/body/"), block.xpointer)
                guard case .position(let p, _)? = resolver.resolve(block.xpointer, percentage: nil, in: book) else {
                    return XCTFail("unresolved \(block.xpointer)")
                }
                XCTAssertEqual(p, BookPosition(chapterIndex: ci, blockIndex: bi), block.xpointer)
            }
        }
    }

    // MARK: - Pictures

    func testInlineImagesReuseTheImagePipeline() throws {
        let book = try Self.importBook("harbour.fb2").book
        let images = book.chapters.flatMap(\.blocks).compactMap(\.image)
        // The map (declared image/jpeg, sniffed as PNG); the 200x4 rule is decoration and the cover is not repeated.
        XCTAssertEqual(images, [BlockImage(id: "i1", width: 64, height: 48, alt: "A map of the harbour")])
        XCTAssertEqual(book.images?.map(\.id), ["i1"])
        XCTAssertEqual(book.images?.first?.mediaType, "image/png")
        let block = try XCTUnwrap(book.chapters[2].blocks.first { $0.image != nil })
        XCTAssertEqual(block.text, "")
        XCTAssertTrue(block.xpointer.hasSuffix("@-"), "image XPointers have no text step")
    }

    func testMissingBinariesFallBackGracefully() throws {
        let imported = try Self.importBook("missing-binary.fb2")
        XCTAssertNil(imported.cover)
        let blocks = imported.book.chapters.flatMap(\.blocks)
        // A picture with a description keeps it; one without leaves nothing; a dangling note link is plain text.
        XCTAssertEqual(blocks.compactMap(\.image), [BlockImage(id: nil, alt: "A lost drawing")])
        XCTAssertEqual(blocks.map(\.text), ["Before.9", "", "See the site."])
        XCTAssertTrue(blocks.allSatisfy { $0.notes == nil })
        XCTAssertNil(imported.book.images)
    }

    // MARK: - Notes

    func testNotesBecomeFootnotesAndLeaveTheFlow() throws {
        let book = try Self.importBook("harbour.fb2").book
        let chapter1 = book.chapters[2].blocks
        XCTAssertEqual(chapter1[1].notes, [NoteReference(location: 31, length: 3, label: "1", kind: .footnote,
                                                         text: "A harbour is a sheltered place for ships.")])
        XCTAssertEqual(chapter1[2].notes, [NoteReference(location: 23, length: 1, label: "2", kind: .footnote,
                                                         text: "An oil lamp.\nIt burned whale oil.")])
        // The same note referenced twice.
        XCTAssertEqual(book.chapters[4].blocks[1].notes?.first?.text, "A harbour is a sheltered place for ships.")
        // The notes body is not read in the flow, nor listed in the TOC.
        let all = book.chapters.flatMap(\.blocks).map(\.text)
        XCTAssertFalse(all.contains("Notes"))
        XCTAssertFalse(all.contains("A harbour is a sheltered place for ships."))
        XCTAssertFalse(book.toc?.contains { $0.title == "Notes" } ?? true)
        // Note ranges point at the marker.
        let text = chapter1[1].text as NSString
        XCTAssertEqual(text.substring(with: NSRange(location: 31, length: 3)), "[1]")
    }

    func testUnreferencedNotesAndLooseTextStayReadable() throws {
        let book = try Self.importBook("loose.fb2").book
        XCTAssertEqual(texts(book), [["A paragraph outside any section."], ["Untitled section."], ["Inner", "Inner text."],
                                     ["Comments"], ["An unreferenced comment."]])
        XCTAssertEqual(book.toc?.map(\.title), ["Inner", "Comments"])
        XCTAssertEqual(book.toc?.map(\.depth), [0, 0])
    }

    // MARK: - FBZ

    func testFBZAndZippedFB2() throws {
        let plain = try Self.importBook("harbour.fb2")
        for name in ["harbour.fbz", "harbour.fb2.zip"] {
            let zipped = try Self.importBook(name)
            XCTAssertEqual(zipped.format, .fbz, name)
            XCTAssertEqual(zipped.book.chapters, plain.book.chapters, name)
            XCTAssertEqual(zipped.book.toc, plain.book.toc, name)
            XCTAssertEqual(zipped.details, plain.details, name)
            XCTAssertEqual(zipped.cover?.data, plain.cover?.data, name)
        }
    }

    // MARK: - Bad input

    func testMalformedXMLIsReadLeniently() throws {
        let book = try Self.importBook("malformed.fb2").book
        XCTAssertEqual(book.metadata.title, "Broken & Bent")
        XCTAssertEqual(book.toc?.map(\.title), ["One", "Two"])
        XCTAssertTrue(book.chapters.flatMap(\.blocks).map(\.text).contains("Cut off he"))
    }

    func testBadFilesThrowClearErrors() throws {
        func assertError(_ url: URL, _ name: String, _ expected: BookImportError, line: UInt = #line) {
            XCTAssertThrowsError(try Self.importer().importBook(at: url, fileName: name), line: line) { error in
                XCTAssertEqual(error as? BookImportError, expected, "\(name): \(error)", line: line)
            }
        }
        assertError(Self.fixture("no-body.fb2"), "no-body.fb2", .noText)
        assertError(Self.fixture("truncated.fbz"), "truncated.fbz", .damagedFile)
        // A FictionBook root and nothing else; an FBZ without an .fb2 inside; not XML at all.
        assertError(try write(Data("<?xml version=\"1.0\"?><FictionBook/>".utf8), as: "bare.fb2"), "bare.fb2", .noText)
        let importer = FB2Importer(identity: FakeIdentity())
        XCTAssertThrowsError(try importer.importBook(at: write(Data("just words".utf8), as: "x.fb2"), format: .fb2,
                                                     fileName: "x.fb2")) { error in
            XCTAssertEqual(error as? BookImportError, .damagedFile)
        }
        XCTAssertThrowsError(try importer.importBook(at: Self.fixture("harbour.fb2"), format: .fbz, fileName: "x.fbz")) {
            XCTAssertEqual($0 as? BookImportError, .damagedFile)
        }
        XCTAssertThrowsError(try importer.importBook(at: write(Data(), as: "e.fb2"), format: .fb2, fileName: "e.fb2")) {
            XCTAssertEqual($0 as? BookImportError, .emptyFile)
        }
    }

    func testTruncatedAndCorruptedCopiesNeverCrash() throws {
        for name in ["harbour.fb2", "mayak-cp1251.fb2", "harbour.fbz"] {
            let data = try Data(contentsOf: Self.fixture(name))
            for cut in stride(from: 1, to: data.count, by: max(1, data.count / 23)) {
                let url = try write(data.prefix(cut), as: name)
                _ = try? Self.importer().importBook(at: url, fileName: name)
            }
            var flipped = [UInt8](data)
            for i in stride(from: 7, to: flipped.count, by: 41) { flipped[i] ^= 0x5A }
            _ = try? Self.importer().importBook(at: try write(Data(flipped), as: name), fileName: name)
        }
    }

    func testDeepNestingIsFlattened() throws {
        let depth = 5000
        let xml = "<?xml version=\"1.0\"?><FictionBook><body>" + String(repeating: "<section>", count: depth)
            + "<p>Deep.</p>" + String(repeating: "</section>", count: depth) + "</body></FictionBook>"
        let imported = try Self.importer().importBook(at: write(Data(xml.utf8), as: "deep.fb2"), fileName: "deep.fb2")
        XCTAssertEqual(imported.book.chapters.flatMap(\.blocks).map(\.text), ["Deep."])
    }
}
