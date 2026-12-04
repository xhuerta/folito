import XCTest
@testable import ReaderCore

/// HTML and HTMLZ import (#162). Fixtures: Tests/Fixtures/HTML, written by scripts/make_fixtures.py (`build_html`;
/// every text is made for the tests).
final class HTMLImportTests: XCTestCase {
    static var dir: URL { EPUBTestSupport.fixturesDir.appendingPathComponent("HTML") }
    static func fixture(_ name: String) -> URL { dir.appendingPathComponent(name) }

    static var importer: BookImporter {
        BookImporter(importers: [EPUBImporter(parser: EPUBParser(identity: FakeIdentity())),
                                 PlainTextImporter(identity: FakeIdentity()), HTMLImporter(identity: FakeIdentity())])
    }

    static func importBook(_ name: String, as fileName: String? = nil) throws -> ImportedBook {
        try importer.importBook(at: fixture(name), fileName: fileName ?? name)
    }

    func write(_ data: Data, as name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func importHTML(_ html: String, as name: String = "page.html") throws -> ImportedBook {
        try Self.importer.importBook(at: try write(Data(html.utf8), as: name), fileName: name)
    }

    func texts(_ book: ProcessedBook) -> [[String]] { book.chapters.map { $0.blocks.map(\.text) } }

    /// Every block's XPointer resolves back to that block.
    func assertPositionsRoundTrip(_ book: ProcessedBook, file: StaticString = #filePath, line: UInt = #line) {
        let resolver = XPointerResolver()
        for (ci, chapter) in book.chapters.enumerated() {
            for block in chapter.blocks {
                guard case .position(let p, _)? = resolver.resolve(block.xpointer, percentage: nil, in: book) else {
                    return XCTFail("\(block.xpointer) does not resolve", file: file, line: line)
                }
                XCTAssertEqual(p.chapterIndex, ci, block.xpointer, file: file, line: line)
                // A long block cut into pieces: every piece points at the start of its element.
                XCTAssertEqual(chapter.blocks[p.blockIndex].xpointer, block.xpointer, file: file, line: line)
            }
        }
    }

    // MARK: - Detection

    func testDetection() throws {
        XCTAssertEqual(FormatDetector.detect(fileAt: Self.fixture("sloppy.html")), .book(.html))
        XCTAssertEqual(FormatDetector.detect(fileAt: Self.fixture("mareas-cp1252.html")), .book(.html))
        XCTAssertEqual(FormatDetector.detect(fileAt: Self.fixture("no-headings.htm")), .book(.html))
        XCTAssertEqual(FormatDetector.detect(fileAt: Self.fixture("keeper.htmlz")), .book(.htmlz))
        // A page without <html> that starts with its text is a page by its name, a text otherwise.
        let loose = Data("Some words first.<br>Then a <b>bold</b> line.<p>And a paragraph.</p>".utf8)
        XCTAssertEqual(FormatDetector.detect(fileAt: try write(loose, as: "loose.html")), .book(.html))
        XCTAssertEqual(FormatDetector.detect(fileAt: try write(loose, as: "loose.txt")), .book(.txt))
        // A page that starts with a paragraph is a page, whatever its name.
        XCTAssertEqual(FormatDetector.detect(fileAt: try write(Data("<p>Hello</p>".utf8), as: "x")), .book(.html))
        XCTAssertTrue(BookImporter.supportedFormats.isSuperset(of: [.html, .htmlz]))
    }

    // MARK: - Sloppy HTML

    func testSloppyHTMLReadsLikeAPage() throws {
        let imported = try Self.importBook("sloppy.html")
        let book = imported.book
        XCTAssertEqual(imported.format, .html)
        XCTAssertEqual(book.metadata.title, "The Tide Tables")
        XCTAssertEqual(book.metadata.authors, ["Ada Example"])
        // No title, style, script or nav text; entities decoded; <br> is a line break; unclosed <p>s end at the next.
        XCTAssertEqual(texts(book), [
            ["Chapter One", "The tide came in\u{00A0}slowly, as it always did.1",
             "Gulls\u{2014}dozens of them\u{2014}waited on the harbour wall.\nNobody fed them.", "", ""],
            ["Chapter Two", "Rain came in from the west & the boats pulled at their ropes.",
             "The keeper lit the lamp at dusk.", "1. The tide tables were printed every spring."],
        ])
        XCTAssertEqual(book.chapters.map(\.title), ["Chapter One", "Chapter Two"])
        XCTAssertEqual(book.chapters[0].blocks[0].style, .heading1)
        XCTAssertEqual(book.chapters[1].blocks[0].style, .heading2)
        // Emphasis survives the tag soup.
        XCTAssertEqual(book.chapters[0].blocks[2].spans, [StyleSpan(location: 35, length: 7, bold: true, italic: false)])
        // Pictures that are not there leave their alt text (#71).
        XCTAssertEqual(book.chapters[0].blocks[3].image, BlockImage(id: nil, alt: "A gull on the wall"))
        XCTAssertEqual(book.chapters[0].blocks[4].image, BlockImage(id: nil, alt: "The old map"))
        XCTAssertNil(book.images)
        // The footnote link becomes a note (#66).
        XCTAssertEqual(book.chapters[0].blocks[1].notes,
                       [NoteReference(location: 42, length: 1, label: "1", kind: .footnote,
                                      text: "The tide tables were printed every spring.")])
        // TOC from the headings: h1 and h2.
        XCTAssertEqual(book.tocSource, .headings)
        XCTAssertEqual(book.toc, [
            TOCEntry(title: "Chapter One", depth: 0, position: BookPosition(chapterIndex: 0, blockIndex: 0)),
            TOCEntry(title: "Chapter Two", depth: 1, position: BookPosition(chapterIndex: 1, blockIndex: 0)),
        ])
        XCTAssertEqual(book.chapters.map(\.spineIndex), [1, 2])
        XCTAssertEqual(book.totalCharacters, texts(book).joined().reduce(0) { $0 + $1.count })
        assertPositionsRoundTrip(book)
    }

    func testWindows1252WithMetaCharset() throws {
        let book = try Self.importBook("mareas-cp1252.html").book
        XCTAssertEqual(book.metadata.title, "Mareas")
        XCTAssertEqual(book.metadata.language, "es")
        XCTAssertEqual(texts(book), [
            ["Capítulo uno", "\u{201C}El café cuesta 2 €\u{201D}, dijo la niña."],
            ["Capítulo dos", "La marea subió \u{2014} despacio."],
        ])
        XCTAssertEqual(book.toc?.map(\.title), ["Capítulo uno", "Capítulo dos"])
        XCTAssertEqual(book.toc?.map(\.depth), [0, 0])
    }

    func testH3HeadingsWhenThereAreNoH1OrH2() throws {
        let book = try Self.importBook("h3-only.html").book
        XCTAssertEqual(texts(book), [["A short preface."], ["First", "One."], ["Second", "Two.", "Aside", "Three."]])
        XCTAssertEqual(book.chapters.map(\.title), [nil, "First", "Second"])
        XCTAssertEqual(book.toc?.map(\.title), ["First", "Second"])
    }

    func testNoHeadingsIsOneChapter() throws {
        let book = try Self.importBook("no-headings.htm").book
        XCTAssertEqual(texts(book), [["Once there was a small boat.", "It sailed home.", "The end."]])
        XCTAssertNil(book.toc)
        // No <title>, no <h1>: the file name.
        XCTAssertEqual(book.metadata.title, "no-headings")
    }

    // MARK: - HTMLZ

    func testHTMLZWithMetadataCoverAndPicture() throws {
        let imported = try Self.importBook("keeper.htmlz")
        let book = imported.book
        XCTAssertEqual(imported.format, .htmlz)
        XCTAssertEqual(book.metadata.title, "The Lighthouse Keeper")
        XCTAssertEqual(book.metadata.authors, ["Ada Example"])
        XCTAssertEqual(book.metadata.language, "en")
        XCTAssertEqual(imported.details?.title, "The Lighthouse Keeper")
        XCTAssertEqual(imported.cover?.path, "cover.png")
        XCTAssertEqual(texts(book), [["Chapter 1", "The lamp was lit at dusk.", ""], ["Chapter 2", "The ships passed safely."]])
        let picture = try XCTUnwrap(book.chapters[0].blocks[2].image)
        XCTAssertEqual(picture.alt, "The lamp")
        XCTAssertNotNil(picture.id)
        XCTAssertEqual(book.images?.count, 1)
        assertPositionsRoundTrip(book)
    }

    func testHTMLZWithoutMetadataTakesThePageTitle() throws {
        let zip = try EPUBTestSupport.makeZip([("book/story.html", Data("<title>Small Boat</title><p>It sailed.".utf8))])
        addTeardownBlock { try? FileManager.default.removeItem(at: zip) }
        let imported = try Self.importer.importBook(at: zip, fileName: "story.htmlz")
        XCTAssertEqual(imported.format, .htmlz)
        XCTAssertEqual(imported.book.metadata.title, "Small Boat")
        XCTAssertNil(imported.details)
        XCTAssertEqual(texts(imported.book), [["It sailed."]])
    }

    // MARK: - Structure

    func testHeadingsWithoutTextBetweenStayInOneChapter() throws {
        let book = try importHTML("<h1>Part One</h1><h2>Chapter 1</h2><p>Text.</p><h2>Chapter 2</h2><p>More.</p>").book
        XCTAssertEqual(texts(book), [["Part One", "Chapter 1", "Text."], ["Chapter 2", "More."]])
        XCTAssertEqual(book.metadata.title, "Part One")
        XCTAssertEqual(book.toc, [
            TOCEntry(title: "Part One", depth: 0, position: BookPosition(chapterIndex: 0, blockIndex: 0)),
            TOCEntry(title: "Chapter 1", depth: 1, position: BookPosition(chapterIndex: 0, blockIndex: 1)),
            TOCEntry(title: "Chapter 2", depth: 1, position: BookPosition(chapterIndex: 1, blockIndex: 0)),
        ])
    }

    func testUnclosedHeadAndXHTML() throws {
        // The body of a page whose <head> is never closed is still read.
        let book = try importHTML("<html><head><title>T</title><body><p>Body text.</p></body></html>").book
        XCTAssertEqual(texts(book), [["Body text."]])
        // Well-formed XHTML goes through the strict reader the same way.
        let xhtml = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>X</title></head>
        <body><nav><ol><li>Contents</li></ol></nav><h1>One</h1><p>A <em>b</em> c.</p></body></html>
        """
        let x = try importHTML(xhtml, as: "page.xhtml").book
        XCTAssertEqual(texts(x), [["One", "A b c."]])
        XCTAssertEqual(x.metadata.title, "X")
    }

    func testEncodings() {
        func decode(_ bytes: [UInt8]) -> String { HTMLPage.decode(Data(bytes)) }
        let cafe: [UInt8] = Array("<meta charset=\"".utf8)
        // Declared Latin-1 / Windows-1252.
        XCTAssertTrue(decode(cafe + Array("iso-8859-1\"><p>caf".utf8) + [0xE9, 0x80]).hasSuffix("café€"))
        // Declared UTF-8.
        XCTAssertTrue(decode(cafe + Array("utf-8\"><p>café".utf8)).hasSuffix("café"))
        // Declared Latin-1, but saved as UTF-8: the bytes win.
        XCTAssertTrue(decode(cafe + Array("iso-8859-1\"><p>café".utf8)).hasSuffix("café"))
        // No declaration: detected.
        XCTAssertTrue(decode(Array("<p>caf".utf8) + [0xE9]).hasSuffix("café"))
        // A BOM beats the declaration.
        XCTAssertTrue(decode([0xEF, 0xBB, 0xBF] + cafe + Array("windows-1252\"><p>café".utf8)).hasSuffix("café"))
        XCTAssertEqual(HTMLPage.declaredCharset(Array("<?xml version=\"1.0\" encoding='ISO-8859-1'?><html>".utf8)),
                       "iso-8859-1")
        XCTAssertEqual(HTMLPage.declaredCharset(
            Array("<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=Shift_JIS\">".utf8)), "shift_jis")
        XCTAssertNil(HTMLPage.declaredCharset(Array("<p>no charset</p>".utf8)))
    }

    // MARK: - Bad input

    func testBadInputNeverCrashes() throws {
        XCTAssertThrowsError(try importHTML("<html><head><title>Empty</title></head><body> &nbsp; </body></html>")) {
            XCTAssertEqual($0 as? BookImportError, .noText)
        }
        XCTAssertThrowsError(try importHTML("<html><body><script>var x = '<p>';</script></body></html>")) {
            XCTAssertEqual($0 as? BookImportError, .noText)
        }
        // A script closed in another letter case ends where it says.
        XCTAssertEqual(texts(try importHTML("<SCRIPT>var p = '<p>x</p>';</script><p>After.</p>").book), [["After."]])
        // Unbalanced and nonsense markup.
        let soup = "<html><p><b><i>a</p></b>b</i><table><tr><td>c<td>d</table></div></span><<>>&bogus; &#xFFFFFF; e"
        XCTAssertFalse(try importHTML(soup).book.chapters.isEmpty)
        // Deep nesting.
        let deep = String(repeating: "<div>", count: 5000) + "deep" + String(repeating: "</div>", count: 10)
        XCTAssertEqual(texts(try importHTML(deep).book), [["deep"]])
        // A damaged HTMLZ.
        let data = try Data(contentsOf: Self.fixture("keeper.htmlz"))
        let truncated = try write(data.prefix(data.count / 2), as: "keeper.htmlz")
        XCTAssertThrowsError(try Self.importer.importBook(at: truncated, fileName: "keeper.htmlz")) {
            XCTAssertEqual($0 as? BookImportError, .damagedFile)
        }
        // An HTMLZ without a page.
        let empty = try EPUBTestSupport.makeZip([("index.htm", Data()), ("metadata.opf", Data("<package/>".utf8))])
        addTeardownBlock { try? FileManager.default.removeItem(at: empty) }
        XCTAssertThrowsError(try Self.importer.importBook(at: empty, fileName: "x.htmlz"))
        // Byte-flipped copies import or throw.
        let page = try Data(contentsOf: Self.fixture("sloppy.html"))
        for seed in 0..<20 {
            var bytes = [UInt8](page)
            for k in 0..<8 { bytes[(seed * 131 + k * 977) % bytes.count] ^= UInt8((seed + k) % 255 + 1) }
            _ = try? Self.importer.importBook(at: try write(Data(bytes), as: "flip.html"), fileName: "flip.html")
        }
    }

    func testOneGiantLineIsCutIntoReadableBlocks() throws {
        // A whole book on one line, without tags between paragraphs: cut at sentence ends.
        let sentence = "The tide came in slowly and the gulls waited on the wall. "
        let html = "<html><body><p>" + String(repeating: sentence, count: 4000) + "<b>End.</b></p></body></html>"
        let book = try importHTML(html).book
        let blocks = book.chapters.flatMap(\.blocks)
        XCTAssertGreaterThan(blocks.count, 50)
        XCTAssertTrue(blocks.allSatisfy { $0.text.count <= HTMLLayout.maxBlockLength })
        XCTAssertTrue(blocks.dropLast().allSatisfy { $0.text.hasSuffix(".") })
        XCTAssertEqual(blocks.last?.spans.last, StyleSpan(location: blocks.last!.text.utf16.count - 4, length: 4,
                                                          bold: true, italic: false))
        XCTAssertEqual(book.totalCharacters, blocks.reduce(0) { $0 + $1.text.count })
        // Text held together by <br>: cut at line breaks.
        let lines = (1...600).map { "Line \($0) of the poem." }.joined(separator: "<br>\n")
        let poem = try importHTML("<body>" + lines + "</body>").book
        let poemBlocks = poem.chapters.flatMap(\.blocks)
        XCTAssertGreaterThan(poemBlocks.count, 1)
        XCTAssertTrue(poemBlocks.allSatisfy { $0.text.count <= HTMLLayout.maxBlockLength })
        XCTAssertTrue(poemBlocks.allSatisfy { $0.text.hasPrefix("Line ") && $0.text.hasSuffix("poem.") })
        XCTAssertEqual(poemBlocks.map(\.text).joined(separator: "\n").components(separatedBy: "\n").count, 600)
        assertPositionsRoundTrip(poem)
        // A line with no spaces at all.
        let solid = try importHTML("<p>" + String(repeating: "x", count: 10_000) + "</p>").book
        XCTAssertEqual(solid.chapters.flatMap(\.blocks).map(\.text.count), [3000, 3000, 3000, 1000])
    }

    func testTooLargeIsRefused() throws {
        let url = try write(Data(), as: "big.html")
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("<html><body><p>".utf8))
        try handle.truncate(atOffset: UInt64(HTMLImporter.maxHTMLBytes + 1))
        try handle.close()
        XCTAssertThrowsError(try HTMLImporter(identity: FakeIdentity()).importBook(at: url, format: .html, fileName: "big.html")) {
            XCTAssertEqual($0 as? BookImportError, .fileTooLarge)
        }
    }

    // MARK: - OPDS

    func testOPDSAcceptsOnlyAPageForHTML() {
        XCTAssertTrue(OPDSClient.looksLike(.html, Data("<!DOCTYPE html><html><body><p>Hi</p></body></html>".utf8)))
        XCTAssertTrue(OPDSClient.looksLike(.html, Data("<p>Hi</p>".utf8)))
        XCTAssertFalse(OPDSClient.looksLike(.html, Data("Just some text, no markup.".utf8)))
        XCTAssertFalse(OPDSClient.looksLike(.html, Data()))
        XCTAssertFalse(OPDSClient.looksLike(.html, Data([0x50, 0x4B, 0x03, 0x04, 0, 0, 0, 0])))
        XCTAssertFalse(OPDSClient.looksLike(.html, Data("<?xml version=\"1.0\"?><FictionBook><body/></FictionBook>".utf8)))
    }
}
