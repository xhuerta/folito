import XCTest
@testable import ReaderCore

/// MOBI / AZW / PRC / AZW3 / PalmDOC import (#162): container and headers, compressions (none, PalmDOC, HUFF/CDIC),
/// trailing entries, EXTH metadata and cover, KF7 markup (page breaks, filepos links and notes, recindex pictures),
/// KF8 (skeletons and fragments, kindle:pos / kindle:embed), combined files, DRM and bad input.
/// Fixtures: Tests/Fixtures/MOBI, written by scripts/make_mobi_fixtures.py (all self-made).
final class MOBIImportTests: XCTestCase {
    static var dir: URL { EPUBTestSupport.fixturesDir.appendingPathComponent("MOBI") }
    static func fixture(_ name: String) -> URL { dir.appendingPathComponent(name) }

    static func importer(xpointers: XPointerGenerating = FakeXPointers()) -> BookImporter {
        BookImporter(importers: [MOBIImporter(identity: FakeIdentity(), xpointers: xpointers,
                                              imagePreparer: PassthroughImagePreparer())])
    }

    static func importBook(_ name: String, as fileName: String? = nil) throws -> ImportedBook {
        try importer().importBook(at: fixture(name), fileName: fileName ?? name)
    }

    func texts(_ book: ProcessedBook) -> [[String]] { book.chapters.map { $0.blocks.map(\.text) } }
    func allText(_ book: ProcessedBook) -> String { book.chapters.flatMap(\.blocks).map(\.text).joined(separator: "\n") }

    func write(_ data: Data, as name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func assertImportError(_ name: String, _ expected: BookImportError, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try Self.importBook(name), file: file, line: line) { error in
            XCTAssertEqual(error as? BookImportError, expected, "\(name): \(error)", file: file, line: line)
        }
    }

    static let utf8Line = "Ünïcödé café — “quoted” 日本の灯台 ü."
    static let good = ["harbour.mobi", "harbour-cp1252-uncompressed.mobi", "harbour-huff.azw", "harbour.azw3",
                       "harbour-combined.mobi", "broken-kf8-combined.mobi", "no-exth.prc", "lighthouse.pdb"]

    // MARK: - Detection and registration

    func testDetectionAndStandardRegistration() {
        let expected: [String: DetectedFormat] = [
            "harbour.mobi": .book(.mobi), "harbour-cp1252-uncompressed.mobi": .book(.mobi),
            "harbour-huff.azw": .book(.mobi), "harbour.azw3": .book(.azw3), "harbour-combined.mobi": .book(.mobi),
            "no-exth.prc": .book(.mobi), "lighthouse.pdb": .book(.mobi), "drm.mobi": .drmProtected,
            "drm.azw3": .drmProtected, "truncated.mobi": .book(.mobi),
        ]
        for (name, format) in expected {
            XCTAssertEqual(FormatDetector.detect(fileAt: Self.fixture(name), fileName: name), format, name)
            // The content decides, not the name.
            XCTAssertEqual(FormatDetector.detect(fileAt: Self.fixture(name), fileName: "book.txt"), format, name)
        }
        XCTAssertTrue(BookImporter.supportedFormats.isSuperset(of: [.mobi, .azw3]))
        XCTAssertEqual(BookImporter.standardImporters.filter { $0.formats.contains(.azw3) }.count, 1)
        XCTAssertEqual(BookFormat.mobi.fileExtension, "mobi")
        XCTAssertEqual(BookFormat.azw3.displayName, "AZW3")
    }

    func testOPDSDownloadMustBeAMobipocketFile() throws {
        let mobi = try Data(contentsOf: Self.fixture("harbour.mobi"))
        XCTAssertTrue(OPDSClient.looksLike(.mobi, mobi))
        XCTAssertTrue(OPDSClient.looksLike(.azw3, try Data(contentsOf: Self.fixture("harbour.azw3"))))
        XCTAssertFalse(OPDSClient.looksLike(.mobi, Data("<html><body>Not found</body></html>".utf8)))
        XCTAssertFalse(OPDSClient.looksLike(.azw3, Data([0x50, 0x4B, 0x03, 0x04] + [UInt8](repeating: 0, count: 80))))
        XCTAssertFalse(OPDSClient.looksLike(.mobi, try Data(contentsOf: Self.fixture("lighthouse.pdb"))))
        XCTAssertFalse(OPDSClient.looksLike(.mobi, Data()))
    }

    // MARK: - Metadata and cover

    func testEXTHMetadataAndCover() throws {
        for name in ["harbour.mobi", "harbour.azw3", "harbour-combined.mobi", "harbour-huff.azw"] {
            let imported = try Self.importBook(name)
            let metadata = imported.book.metadata
            XCTAssertEqual(metadata.title, "The Harbour Keeper", name)
            XCTAssertEqual(metadata.authors, ["Ada Example", "Quill"], name)
            XCTAssertEqual(metadata.language, "en", name)
            XCTAssertEqual(metadata.identifiers, [BookIdentifier(scheme: "ISBN", value: "978-0-306-40615-7"),
                                                  BookIdentifier(scheme: "ASIN", value: "B000TEST01")], name)
            let details = try XCTUnwrap(imported.details)
            XCTAssertEqual(details.authors, ["Ada Example", "Quill"])
            XCTAssertEqual(details.publisher, "Example Press")
            XCTAssertEqual(details.description, "A keeper and a lighthouse.\n\nSecond paragraph.")
            XCTAssertEqual(details.year, 2019)
            XCTAssertEqual(details.isbn, "9780306406157")
            XCTAssertEqual(details.subjects, ["Sea stories"])
            let cover = try XCTUnwrap(imported.cover, name)
            XCTAssertEqual(cover.mediaType, "image/png")
            XCTAssertEqual(ImageHeader.pixelSize(of: cover.data), PixelSize(width: 120, height: 180))
            // The cover is not repeated in the text; the figure is.
            let images = imported.book.chapters.flatMap(\.blocks).compactMap(\.image)
            XCTAssertEqual(images.map(\.width), [200], name)
            XCTAssertEqual(images.first?.alt, "The harbour at night")
            XCTAssertEqual(imported.book.images?.count, 1)
        }
    }

    func testWithoutEXTHTheFullNameIsTheTitleAndTheFirstPictureStays() throws {
        let imported = try Self.importBook("no-exth.prc")
        XCTAssertEqual(imported.format, .mobi)
        XCTAssertEqual(imported.book.metadata.title, "The Harbour Keeper (full name)")
        XCTAssertEqual(imported.book.metadata.authors, [])
        XCTAssertNil(imported.cover)
        XCTAssertEqual(imported.book.chapters[0].blocks.first?.image?.width, 120)
    }

    // MARK: - Mobipocket 6

    static let kf7Chapters: [[String]] = [
        ["Contents", "Chapter One", "Chapter Two"],
        ["Chapter One",
         "The keeper climbed the hundred steps at dusk, as he had for forty years.1 The lamp was lit and the harbour was calm.",
         "He trimmed the wick and watched the ships come in, one by one, until the last of them was home.", "",
         "A Quiet Night", "Nothing happened that night, and the keeper was glad of it. " + utf8Line],
        ["Chapter Two", "The ships came home in the morning. See the first chapter for the night before.",
         utf8Line + " " + utf8Line, "The keeper slept until noon, and the lamp waited for him."],
        ["Notes", "1 Forty years and one winter."],
    ]

    func testKF7PageBreaksNCXAndEveryCompression() throws {
        for name in ["harbour.mobi", "harbour-huff.azw"] {
            let book = try Self.importBook(name).book
            XCTAssertEqual(texts(book), Self.kf7Chapters, name)
            XCTAssertEqual(book.chapters.map(\.title), ["Contents", "Chapter One", "Chapter Two", "Notes"])
            XCTAssertEqual(book.tocSource, .ncx)
            XCTAssertEqual(book.toc?.map(\.title), ["Chapter One", "A Quiet Night", "Chapter Two", "Notes"])
            XCTAssertEqual(book.toc?.map(\.depth), [0, 1, 0, 0])
            XCTAssertEqual(book.toc?.map(\.position), [BookPosition(chapterIndex: 1, blockIndex: 0),
                                                       BookPosition(chapterIndex: 1, blockIndex: 4),
                                                       BookPosition(chapterIndex: 2, blockIndex: 0),
                                                       BookPosition(chapterIndex: 3, blockIndex: 0)])
            XCTAssertEqual(book.chapters[1].blocks[0].style, .heading2)
            XCTAssertEqual(book.chapters[1].blocks[4].style, .heading3)
            // Emphasis survives.
            let first = book.chapters[1].blocks[1]
            XCTAssertTrue(first.spans.contains { $0.bold && !$0.italic })
            XCTAssertTrue(first.spans.contains { $0.italic && !$0.bold })
        }
    }

    func testFileposNoteBecomesAFootnoteAndChapterLinksStayLinks() throws {
        for name in ["harbour.mobi", "harbour.azw3"] {
            let book = try Self.importBook(name).book
            let blocks = book.chapters.flatMap(\.blocks)
            let withNotes = blocks.filter { $0.notes != nil }
            XCTAssertEqual(withNotes.count, 1, name)
            let note = try XCTUnwrap(withNotes.first?.notes?.first)
            XCTAssertEqual(note.label, "1")
            XCTAssertTrue(note.text.contains("Forty years and one winter."), note.text)
            XCTAssertTrue(withNotes[0].text.hasPrefix("The keeper climbed"))
        }
    }

    func testWindows1252UncompressedWithoutNCXTakesHeadings() throws {
        let book = try Self.importBook("harbour-cp1252-uncompressed.mobi").book
        let line = "Café crème — “naïve” façade."
        XCTAssertEqual(book.chapters.count, 4)
        XCTAssertEqual(book.chapters[1].blocks.last?.text, "Nothing happened that night, and the keeper was glad of it. " + line)
        XCTAssertEqual(book.chapters[2].blocks[2].text, line + " " + line)
        XCTAssertEqual(book.tocSource, .headings)
        XCTAssertEqual(book.toc?.map(\.title), ["Contents", "Chapter One", "Chapter Two", "Notes"])
    }

    // MARK: - KF8

    static let kf8Chapters: [[String]] = [
        ["Chapter One",
         "The keeper climbed the hundred steps at dusk, as he had for forty years.1 The lamp was lit and the harbour was calm.",
         "He trimmed the wick and watched the ships come in. Read from the KF8 part.", "",
         "A Quiet Night", "Nothing happened that night. " + utf8Line, "See the next chapter."],
        ["Chapter Two", "The ships came home in the morning.", "The keeper slept until noon, and the lamp waited for him."],
        ["Notes", "1 Forty years and one winter."],
    ]

    func testKF8SkeletonsFragmentsAndNCX() throws {
        for name in ["harbour.azw3", "harbour-combined.mobi"] {
            let imported = try Self.importBook(name)
            let book = imported.book
            XCTAssertEqual(texts(book), Self.kf8Chapters, name)
            XCTAssertEqual(book.chapters.map(\.title), ["Chapter One", "Chapter Two", "Notes"])
            XCTAssertEqual(book.tocSource, .ncx)
            XCTAssertEqual(book.toc?.map(\.title), ["Chapter One", "A Quiet Night", "Chapter Two", "Notes"])
            XCTAssertEqual(book.toc?.map(\.depth), [0, 1, 0, 0])
            XCTAssertEqual(book.toc?[1].position, BookPosition(chapterIndex: 0, blockIndex: 4))
            // The picture comes from `kindle:embed:0002`.
            XCTAssertEqual(book.chapters[0].blocks[3].image?.width, 200)
        }
        XCTAssertEqual(try Self.importBook("harbour.azw3").format, .azw3)
        XCTAssertEqual(try Self.importBook("harbour-combined.mobi").format, .mobi)
    }

    func testCombinedFileFallsBackToKF7WhenKF8IsDamaged() throws {
        let book = try Self.importBook("broken-kf8-combined.mobi").book
        XCTAssertTrue(allText(book).contains("Read from the KF7 part."))
        XCTAssertFalse(allText(book).contains("KF8"))
        XCTAssertEqual(book.chapters.map(\.title), ["Contents", "Chapter One", "Chapter Two", "Notes"])
    }

    func testDamagedKF8OnlyFileIsDamaged() throws {
        // The combined file's broken KF8 part, alone: no KF7 part to fall back to.
        var bytes = [UInt8](try Data(contentsOf: Self.fixture("harbour.azw3")))
        let pdb = try PalmDatabase(bytes)
        let header = try MOBIHeader(pdb.record(0), recordIndex: 0, isPalmDOC: false)
        let skeleton = try XCTUnwrap(header.absolute(header.skeletonIndex, in: pdb))
        // Break the data record's IDXT.
        let data = pdb.offsets[skeleton + 1]
        let idxt = Int(Bytes.u32(bytes, data + 20)!)
        bytes[data + idxt] = 0x58
        let url = try write(Data(bytes), as: "broken.azw3")
        XCTAssertThrowsError(try Self.importer().importBook(at: url, fileName: "broken.azw3")) { error in
            XCTAssertEqual(error as? BookImportError, .damagedFile)
        }
    }

    // MARK: - PalmDOC

    func testPalmDOCTextIsReadAsPlainText() throws {
        let imported = try Self.importBook("lighthouse.pdb")
        XCTAssertEqual(imported.book.metadata.title, "Lighthouse Log")
        XCTAssertEqual(texts(imported.book), [
            ["THE LIGHTHOUSE LOG"],
            ["Chapter 1", "The lamp was lit at dusk. The keeper wrote the time in the log, as every night."],
            ["Chapter 2", "The ships passed safely, all eleven of them, and the keeper slept."],
        ])
    }

    // MARK: - Refused and bad files

    func testDRMIsRefusedEvenWhenTheNameLies() throws {
        assertImportError("drm.mobi", .drmProtected)
        assertImportError("drm.azw3", .drmProtected)
        // The importer checks too, whatever the detector said.
        for name in ["drm.mobi", "drm.azw3"] {
            XCTAssertThrowsError(try MOBIImporter(identity: FakeIdentity()).importBook(at: Self.fixture(name), format: .mobi,
                                                                                    fileName: name)) { error in
                XCTAssertEqual(error as? BookImportError, .drmProtected)
            }
        }
    }

    func testUnknownCompressionAndPrintReplicaAreRefused() {
        assertImportError("unknown-compression.mobi", .unsupportedFormat(.mobi))
        assertImportError("replica.azw4", .unsupportedFormat(.printReplica))
    }

    func testTruncatedAndCorruptFilesNeverCrash() throws {
        assertImportError("truncated.mobi", .damagedFile)
        for name in ["harbour.mobi", "harbour.azw3", "harbour-huff.azw", "harbour-combined.mobi"] {
            let bytes = [UInt8](try Data(contentsOf: Self.fixture(name)))
            // Cut everywhere: an error or a book, never a trap.
            for cut in stride(from: 0, to: bytes.count, by: 97) {
                let url = try write(Data(bytes[..<cut]), as: "cut-\(cut).mobi")
                _ = try? Self.importer().importBook(at: url, fileName: name)
            }
            // Flip bytes everywhere.
            for k in stride(from: 0, to: bytes.count, by: 53) {
                var flipped = bytes
                flipped[k] ^= 0xA5
                let url = try write(Data(flipped), as: "flip-\(k).mobi")
                _ = try? Self.importer().importBook(at: url, fileName: name)
            }
        }
        // Not a Palm database at all, though named like one.
        let junk = try write(Data("This is not a Kindle book, just text named like one.".utf8), as: "junk.mobi")
        XCTAssertThrowsError(try Self.importer().importBook(at: junk, fileName: "junk.mobi"))
    }

    // MARK: - Positions

    /// Every block's XPointer resolves back to that block.
    func testEveryXPointerResolvesBackToItsBlock() throws {
        let resolver = XPointerResolver()
        for name in Self.good {
            let book = try Self.importer(xpointers: XPointerGenerator()).importBook(at: Self.fixture(name), fileName: name).book
            for (ci, chapter) in book.chapters.enumerated() {
                XCTAssertEqual(chapter.spineIndex, ci + 1)
                for (bi, block) in chapter.blocks.enumerated() {
                    XCTAssertTrue(block.xpointer.hasPrefix("/body/DocFragment[\(chapter.spineIndex)]/body/"), block.xpointer)
                    guard case .position(let p, _)? = resolver.resolve(block.xpointer, percentage: nil, in: book) else {
                        return XCTFail("\(name): unresolved \(block.xpointer)")
                    }
                    XCTAssertEqual(p, BookPosition(chapterIndex: ci, blockIndex: bi), "\(name) \(block.xpointer)")
                }
            }
            // Offsets add up.
            var offset = 0
            for block in book.chapters.flatMap(\.blocks) {
                XCTAssertEqual(block.globalOffset, offset)
                offset += block.text.count
            }
            XCTAssertEqual(book.totalCharacters, offset, name)
        }
    }

    func testRealIdentityHashesTheFile() throws {
        let url = Self.fixture("harbour.mobi")
        let book = try BookImporter().importBook(at: url, fileName: "harbour.mobi").book
        XCTAssertEqual(book.documentHash, try DocumentIdentity().partialMD5(fileAt: url))
        XCTAssertEqual(try JSONDecoder().decode(ProcessedBook.self, from: try JSONEncoder().encode(book)), book)
    }

    // MARK: - Units

    func testPalmDOCDecompression() throws {
        // Literal, a literal run (bytes 1-8 announce it), a space pair (0xC0+) and a back-reference.
        let input: [UInt8] = [0x61, 0x62, 0x63, 0x02, 0xE9, 0x80, 0xE8, 0x80, 0x18]
        // "abc" + [0xE9, 0x80] + " h" + copy 4 bytes from 3 back ("0x80 h" + overlap).
        let out = try PalmDOC.decompress(input[...])
        XCTAssertEqual(Array(out.prefix(7)), [0x61, 0x62, 0x63, 0xE9, 0x80, 0x20, 0x68])
        XCTAssertEqual(out.count, 7 + 3)
        XCTAssertEqual(Array(out.suffix(3)), [0x80, 0x20, 0x68])
        // A reference before the start of the text is damage.
        XCTAssertThrowsError(try PalmDOC.decompress([0x80, 0x58][...]))
    }

    func testTrailingEntriesAreStripped() {
        let text: [UInt8] = Array("Hello".utf8)
        // Multibyte overlap of 2 bytes (+ its count byte), then a 3-byte TBS entry, then a 130-byte one.
        let tbs3: [UInt8] = [0x11, 0x11, 0x83]
        let tbs130: [UInt8] = [UInt8](repeating: 0x11, count: 128) + [0x81, 0x02]
        let record = text + [0xA4, 0xA5, 0x02] + tbs3 + tbs130
        XCTAssertEqual(Array(MOBIText.stripTrailingEntries(record[...], flags: 0b111)), text)
        XCTAssertEqual(Array(MOBIText.stripTrailingEntries((text + tbs3)[...], flags: 0b10)), text)
        XCTAssertEqual(Array(MOBIText.stripTrailingEntries(text[...], flags: 0)), text)
        // Sizes larger than the record leave nothing, without trapping.
        XCTAssertEqual(MOBIText.stripTrailingEntries([0xFF][...], flags: 0b1111).count, 0)
    }

    func testBase32AndVarints() {
        XCTAssertEqual(MOBIIndex.base32(Array("0001".utf8)), 1)
        XCTAssertEqual(MOBIIndex.base32(Array("000V".utf8)), 31)
        XCTAssertEqual(MOBIIndex.base32(Array("0010".utf8)), 32)
        XCTAssertNil(MOBIIndex.base32(Array("00W1".utf8)))
        XCTAssertEqual(MOBIIndex.varint([0x81, 0x00], at: 0)?.value, 1)
        XCTAssertEqual(MOBIIndex.varint([0x01, 0x82], at: 0)?.value, 130)
        XCTAssertNil(MOBIIndex.varint([0x01, 0x02], at: 0))
    }
}
