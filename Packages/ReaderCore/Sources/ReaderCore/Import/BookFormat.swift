import Foundation

/// A reflowable ebook format Folito recognizes (#162). Recognizing a format does not mean it can be imported:
/// a format is importable when a `BookFormatImporter` registered with `BookImporter` handles it. The others are
/// refused with `BookImportError.formatNotImportable` (a format is recognized before its importer exists, so a book
/// in it gets a clear message instead of being read as plain text).
public enum BookFormat: String, Codable, Sendable, CaseIterable {
    case epub
    /// Kobo's EPUB variant (`.kepub.epub`, `.kepub`): an EPUB with `koboSpan` markup.
    case kepub
    case txt
    /// Calibre's zipped text: a `.txt` with `metadata.opf` (and maybe a cover).
    case txtz
    case fb2
    /// Zipped FB2.
    case fbz
    case html
    /// Calibre's zipped HTML (`index.html` + `metadata.opf`).
    case htmlz
    /// Mobipocket 6 (`.mobi`, `.prc`, `.azw`), a combined KF7 + KF8 file, or a PalmDOC text (`TEXtREAd`).
    case mobi
    /// KF8 only (`.azw3`).
    case azw3

    /// The name shown to the user ("EPUB", "TXT"), the same in every language.
    public var displayName: String {
        switch self {
        case .epub: return "EPUB"
        case .kepub: return "KEPUB"
        case .txt: return "TXT"
        case .txtz: return "TXTZ"
        case .fb2: return "FB2"
        case .fbz: return "FBZ"
        case .html: return "HTML"
        case .htmlz: return "HTMLZ"
        case .mobi: return "MOBI"
        case .azw3: return "AZW3"
        }
    }

    /// The extension a file of this format is kept under (the original kept next to the converted book).
    public var fileExtension: String {
        switch self {
        case .kepub: return "epub"  // a KEPUB is an EPUB; `.kepub.epub` is how Kobo names them
        default: return rawValue
        }
    }

    /// An EPUB container (EPUB, KEPUB): the formats Readest takes as "EPUB" and that keep an EPUB original.
    public var isEPUBContainer: Bool { self == .epub || self == .kepub }

    /// The media types catalogs (OPDS) use for this format, the canonical one first.
    public var mediaTypes: [String] {
        switch self {
        case .epub: return ["application/epub+zip"]
        case .kepub: return ["application/kepub+zip", "application/x-kobo-epub+zip"]
        case .txt: return ["text/plain"]
        case .txtz: return ["application/txtz", "application/x-txtz"]
        case .fb2: return ["application/x-fictionbook+xml", "application/fb2+xml", "text/fb2+xml", "application/x-fb2"]
        case .fbz: return ["application/x-zip-compressed-fb2", "application/fb2+zip", "application/x-fbz"]
        case .html: return ["text/html", "application/xhtml+xml"]
        case .htmlz: return ["application/htmlz", "application/x-htmlz"]
        case .mobi: return ["application/x-mobipocket-ebook", "application/x-mobi", "application/vnd.amazon.ebook"]
        case .azw3: return ["application/x-mobi8-ebook", "application/vnd.amazon.mobi8-ebook"]
        }
    }

    /// The format a file extension names, if any (`kepub` for `.kepub` and `.kepub.epub`). Only a hint: the
    /// content decides (`FormatDetector`).
    public static func fromFileName(_ name: String) -> BookFormat? {
        let lower = name.lowercased()
        if lower.hasSuffix(".kepub.epub") || lower.hasSuffix(".kepub") { return .kepub }
        switch (lower as NSString).pathExtension {
        case "epub", "epub3": return .epub
        case "txt", "text": return .txt
        case "txtz": return .txtz
        case "fb2": return .fb2
        case "fbz": return .fbz
        case "html", "htm", "xhtml": return .html
        case "htmlz": return .htmlz
        case "mobi", "prc", "azw": return .mobi
        case "azw3", "kf8": return .azw3
        default: return nil
        }
    }

    /// The format of an OPDS media type (parameters ignored), if it is one of these.
    public static func fromMediaType(_ type: String) -> BookFormat? {
        let base = OPDSMediaType.base(type)
        return allCases.first { $0.mediaTypes.contains(base) }
    }
}

/// A format Folito recognizes but does not import: fixed-layout and image formats, which cannot be reflowed for
/// a watch, and Kindle variants it cannot read.
public enum UnsupportedBookFormat: String, Sendable, Equatable, CaseIterable {
    case pdf
    /// CBZ, CBR, CB7: comic archives of page images.
    case comic
    case djvu
    /// A Mobipocket / Kindle book in a variant Folito cannot read (an unknown text compression).
    case mobi
    /// Amazon Topaz (AZW1, TPZ).
    case topaz
    /// Kindle Print Replica (AZW4): a PDF inside a Kindle file.
    case printReplica

    public var displayName: String {
        switch self {
        case .pdf: return "PDF"
        case .comic: return "CBZ/CBR"
        case .djvu: return "DjVu"
        case .mobi: return "MOBI/AZW"
        case .topaz: return "AZW (Topaz)"
        case .printReplica: return "Print Replica (AZW4)"
        }
    }

    /// Pages with a fixed layout (or page images): they can never be reflowed for the watch.
    public var isFixedLayout: Bool { self == .pdf || self == .comic || self == .djvu || self == .printReplica }
}

/// Why a file could not be imported, before (or apart from) the format's own parse errors (`EPUBError`).
public enum BookImportError: Error, Equatable, Sendable {
    /// A format Folito recognizes but cannot import (PDF, comics, Topaz, ...).
    case unsupportedFormat(UnsupportedBookFormat)
    /// A reflowable format Folito recognizes but has no importer for yet (FB2, HTML until their importers land).
    case formatNotImportable(BookFormat)
    /// The book is DRM-protected (Adobe ADEPT, Apple FairPlay, encrypted EPUB content, encrypted Kindle books, ...).
    case drmProtected
    /// Not a book in any format Folito knows (random bytes, an unknown archive, ...).
    case unrecognizedFormat
    /// The file has no bytes.
    case emptyFile
    /// An archive (TXTZ, ...) that cannot be read.
    case damagedFile
    /// The file decodes but holds no readable text.
    case noText
    /// The text (or the text entry of an archive) is larger than Folito converts.
    case fileTooLarge
}
