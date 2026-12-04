import Foundation

/// A book converted for the watch, with what the iPhone shows about it (#162).
public struct ImportedBook: Sendable {
    /// What the watch reads: blocks, TOC, notes, metadata, images.
    public var book: ProcessedBook
    /// The format the file was read as.
    public var format: BookFormat
    /// Descriptive metadata, when the format has any (EPUB package, TXTZ `metadata.opf`).
    public var details: EPUBDetails?
    /// The cover image, when the format has one.
    public var cover: EPUBCover?

    public init(book: ProcessedBook, format: BookFormat, details: EPUBDetails? = nil, cover: EPUBCover? = nil) {
        self.book = book
        self.format = format
        self.details = details
        self.cover = cover
    }
}

/// Converts the files of one or more formats into an `ImportedBook`. A new format (FB2, HTML, ...) is one more
/// conformance registered in `BookImporter.standardImporters`; detection (`FormatDetector`) already knows it.
public protocol BookFormatImporter: Sendable {
    /// The formats this importer reads.
    var formats: Set<BookFormat> { get }
    /// - Parameters:
    ///   - url: the file (a temporary copy; its name is meaningless).
    ///   - format: the detected format, one of `formats`.
    ///   - fileName: the name the user knows the file by, for a title when the book has none.
    func importBook(at url: URL, format: BookFormat, fileName: String) throws -> ImportedBook
}

/// The single entry point of every import (Library, Files, share sheet, catalogs, Readest downloads).
public protocol BookImporting: Sendable {
    func importBook(at url: URL, fileName: String?) throws -> ImportedBook
}

/// Detects the format from the content and hands the file to the importer of that format. Recognized formats
/// without an importer, unsupported and DRM-protected files throw `BookImportError`; the importers throw their
/// own parse errors (`EPUBError`, `BookImportError`).
public struct BookImporter: BookImporting {
    public let importers: [any BookFormatImporter]

    /// Every format Folito imports today, in the order they are registered.
    public static var standardImporters: [any BookFormatImporter] {
        [EPUBImporter(), PlainTextImporter(), HTMLImporter(), FB2Importer(), MOBIImporter()]
        // Further formats (#162): add their importers here.
    }

    public init(importers: [any BookFormatImporter] = BookImporter.standardImporters) {
        self.importers = importers
    }

    /// The formats some registered importer reads.
    public var supportedFormats: Set<BookFormat> { importers.reduce(into: []) { $0.formUnion($1.formats) } }

    /// The formats the standard importers read (OPDS downloads, file pickers).
    public static var supportedFormats: Set<BookFormat> { BookImporter().supportedFormats }

    public func importBook(at url: URL, fileName: String? = nil) throws -> ImportedBook {
        let name = fileName ?? url.lastPathComponent
        switch FormatDetector.detect(fileAt: url, fileName: name) {
        case .book(let format):
            guard let importer = importers.first(where: { $0.formats.contains(format) }) else {
                throw BookImportError.formatNotImportable(format)
            }
            return try importer.importBook(at: url, format: format, fileName: name)
        case .unsupported(let format): throw BookImportError.unsupportedFormat(format)
        case .drmProtected: throw BookImportError.drmProtected
        case .empty: throw BookImportError.emptyFile
        case .unknown:
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                throw EPUBError.invalidArchive
            }
            throw BookImportError.unrecognizedFormat
        }
    }

    /// A book's title from its file name: without the extension (both of `.kepub.epub`), or nil when empty.
    public static func title(fromFileName name: String) -> String? {
        var base = (name as NSString).lastPathComponent
        if base.lowercased().hasSuffix(".kepub.epub") { base = String(base.dropLast(".kepub.epub".count)) }
        else if let dot = base.lastIndex(of: ".") { base = String(base[..<dot]) }
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// EPUB and KEPUB. A KEPUB is processed as the same EPUB without its Kobo markup (`KoboMarkupFilter`), so the
/// text, the positions and word lookup are those of the EPUB it was made from.
public struct EPUBImporter: BookFormatImporter {
    public let formats: Set<BookFormat> = [.epub, .kepub]
    private let parser: EPUBParser
    private let kepubParser: EPUBParser

    public init(parser: EPUBParser = EPUBParser()) {
        self.parser = parser
        self.kepubParser = parser.strippingKoboMarkup()
    }

    public func importBook(at url: URL, format: BookFormat, fileName: String) throws -> ImportedBook {
        let book = try (format == .kepub ? kepubParser : parser).process(epubAt: url)
        // Details and cover are extras: a book whose metadata cannot be read still imports.
        let extras = try? EPUBMetadataReader.read(epubAt: url)
        return ImportedBook(book: book, format: format, details: extras?.details, cover: extras?.cover)
    }
}
