import Foundation

/// What a file is, decided from its content (#162). The file name's extension is only a hint: it tells KEPUB
/// from EPUB when the markup does not, and it keeps a damaged `.epub` from being read as text.
public enum DetectedFormat: Equatable, Sendable {
    /// A reflowable format Folito recognizes (importable when an importer handles it).
    case book(BookFormat)
    /// A format Folito recognizes and refuses (PDF, comics, MOBI, ...).
    case unsupported(UnsupportedBookFormat)
    /// The book is DRM-protected.
    case drmProtected
    /// The file has no bytes.
    case empty
    /// Nothing Folito knows.
    case unknown
}

public enum FormatDetector {
    /// Bytes read for sniffing; the whole file is only read by the importer.
    static let sniffLength = 64 * 1024

    public static func detect(fileAt url: URL, fileName: String? = nil) -> DetectedFormat {
        let hint = BookFormat.fromFileName(fileName ?? url.lastPathComponent)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .unknown }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: sniffLength)) ?? Data()
        guard !head.isEmpty else { return .empty }
        let bytes = [UInt8](head)

        if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) || bytes.starts(with: [0x50, 0x4B, 0x05, 0x06]) {
            return detectZip(at: url, hint: hint, nameHint: (fileName ?? url.lastPathComponent).lowercased())
        }
        if let magic = binaryMagic(bytes, hint: hint) { return magic }
        // A file named .epub that is not a ZIP is a damaged EPUB, not a text file: the EPUB importer says so.
        if hint?.isEPUBContainer == true || [.txtz, .fbz, .htmlz, .mobi, .azw3].contains(hint) { return .book(hint!) }

        let decoded = TextEncodingDetector.decode(head)
        guard TextEncodingDetector.looksLikeText(decoded.text) else { return .unknown }
        if let markup = markupFormat(decoded.text) { return markup }
        // A page named .html that does not start with markup (text, then tags) is still a page.
        if hint == .html, looksLikeHTML(decoded.text) { return .book(.html) }
        return .book(.txt)
    }

    // MARK: - Magic numbers

    static func binaryMagic(_ bytes: [UInt8], hint: BookFormat?) -> DetectedFormat? {
        func has(_ magic: String, at offset: Int = 0) -> Bool {
            let m = Array(magic.utf8)
            return bytes.count >= offset + m.count && Array(bytes[offset..<offset + m.count]) == m
        }
        // %PDF may follow a few junk bytes.
        if let i = bytes.prefix(1024).firstIndex(of: 0x25), has("%PDF-", at: i) { return .unsupported(.pdf) }
        if has("AT&TFORM") || (has("FORM") && (has("DJVU", at: 8) || has("DJVM", at: 8))) { return .unsupported(.djvu) }
        if has("TEXtREAd", at: 60) { return .book(.mobi) }
        if has("BOOKMOBI", at: 60) { return mobipocket(bytes, hint: hint) }
        if has("TPZ0") || has("TPZ") && bytes.count > 3 && bytes[3] < 0x20 { return .unsupported(.topaz) }
        // RAR and 7-Zip: comic archives (CBR / CB7); nothing else Folito would read comes in them.
        if has("Rar!\u{1A}\u{07}") || bytes.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .unsupported(.comic) }
        return nil
    }

    /// A Mobipocket / Kindle book: encrypted (DRM), KF8 only (AZW3) or MOBI (Mobipocket 6 or combined KF7 + KF8),
    /// from record 0 when it is in the sniffed bytes, else from the name.
    static func mobipocket(_ bytes: [UInt8], hint: BookFormat?) -> DetectedFormat {
        let fallback: DetectedFormat = .book(hint == .azw3 ? .azw3 : .mobi)
        guard let start = Bytes.u32(bytes, 78).map(Int.init), start + 40 <= bytes.count,
              Bytes.has(bytes, "MOBI", at: start + 16) else { return fallback }
        if let encryption = Bytes.u16(bytes, start + 12), encryption != 0 { return .drmProtected }
        if let version = Bytes.u32(bytes, start + 36), version >= 8 { return .book(.azw3) }
        return .book(.mobi)
    }

    // MARK: - ZIP containers

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "bmp", "avif", "heic", "jxl"]

    static func detectZip(at url: URL, hint: BookFormat?, nameHint: String) -> DetectedFormat {
        guard let zip = try? ZipReader(url: url, maxEntrySize: 4 * 1024 * 1024, maxTotalSize: 16 * 1024 * 1024) else {
            // An unreadable archive: let the importer of the named format report the damage (EPUB by default).
            if let hint, [.txtz, .fbz, .htmlz].contains(hint) { return .book(hint) }
            return .book(hint == .kepub ? .kepub : .epub)
        }
        let paths = zip.paths
        let mimetype = (try? zip.data(at: "mimetype")).map { String(decoding: $0, as: UTF8.self) }?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isEPUB = mimetype == "application/epub+zip" || mimetype == "application/kepub+zip"
            || zip.contains("META-INF/container.xml")
        if isEPUB {
            if isDRMProtected(zip) { return .drmProtected }
            return .book(isKEPUB(zip, paths: paths, nameHint: nameHint, mimetype: mimetype) ? .kepub : .epub)
        }
        if let mimetype, mimetype.contains("comicbook") || mimetype == "application/vnd.comicbook+zip" {
            return .unsupported(.comic)
        }

        func ext(_ p: String) -> String { (p as NSString).pathExtension.lowercased() }
        let content = paths.filter { !$0.hasPrefix("__MACOSX/") && !($0 as NSString).lastPathComponent.hasPrefix(".") }
        if content.contains(where: { ext($0) == "fb2" }) { return .book(.fbz) }
        let texts = content.filter { ext($0) == "txt" || ext($0) == "text" }
        let pages = content.filter { ["html", "htm", "xhtml"].contains(ext($0)) }
        if !pages.isEmpty, hint != .txtz { return .book(.htmlz) }
        if !texts.isEmpty { return .book(.txtz) }
        let images = content.filter { imageExtensions.contains(ext($0)) }
        if !images.isEmpty, images.count * 2 >= content.count { return .unsupported(.comic) }
        return .unknown
    }

    /// Kobo's marker: the `koboSpan` wrappers in the text documents (the file name alone also counts).
    static func isKEPUB(_ zip: ZipReader, paths: [String], nameHint: String, mimetype: String?) -> Bool {
        if nameHint.hasSuffix(".kepub.epub") || nameHint.hasSuffix(".kepub") || mimetype == "application/kepub+zip" {
            return true
        }
        let documents = paths.filter {
            let e = ($0 as NSString).pathExtension.lowercased()
            return e == "xhtml" || e == "html" || e == "htm"
        }
        for path in documents.prefix(4) {
            guard let data = try? zip.data(at: path) else { continue }
            if String(decoding: data.prefix(256 * 1024), as: UTF8.self).contains("koboSpan") { return true }
        }
        return false
    }

    /// Font obfuscation (IDPF, Adobe) leaves the text readable; any other encryption, or a rights file, is DRM.
    static let fontObfuscation: Set<String> = [
        "http://www.idpf.org/2008/embedding",
        "http://ns.adobe.com/pdf/enc#rc",
    ]

    static func isDRMProtected(_ zip: ZipReader) -> Bool {
        // Adobe ADEPT (rights.xml), Apple FairPlay (sinf.xml), Barnes & Noble.
        for marker in ["META-INF/rights.xml", "META-INF/sinf.xml"] where zip.contains(marker) { return true }
        guard zip.contains("META-INF/encryption.xml"),
              let data = try? zip.data(at: "META-INF/encryption.xml"),
              let root = try? XMLTreeBuilder.parse(data, what: "encryption.xml") else { return false }
        let encrypted = root.descendants("encrypteddata")
        guard !encrypted.isEmpty else { return false }
        return encrypted.contains { item in
            let algorithm = item.descendants("encryptionmethod").first?.attributes["algorithm"]?.lowercased() ?? ""
            return !fontObfuscation.contains(algorithm)
        }
    }

    // MARK: - Text and markup

    /// FB2 (root `FictionBook`) and HTML (a `<!DOCTYPE html>` or an `<html>` root) among text files.
    static func markupFormat(_ text: String) -> DetectedFormat? {
        guard let root = firstElementName(text) else { return nil }
        switch root {
        case "fictionbook": return .book(.fb2)
        case "html", "!doctype html": return .book(.html)
        // HTML without `<html>`: a page that starts with its head or its text.
        case _ where htmlStartElements.contains(root): return .book(.html)
        // Some other XML document (an OPF, an SVG, a feed): not a book, and not text to read either.
        default: return text.hasPrefix("<?xml") ? .unknown : nil
        }
    }

    /// Elements a page without `<html>` starts with (sloppy HTML, #162).
    static let htmlStartElements: Set<String> = [
        "head", "body", "title", "meta", "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "br", "center", "table",
        "font", "b", "i", "pre", "blockquote", "hr", "style", "link",
    ]

    /// Whether text holds HTML tags: an opening and a closing tag of common HTML elements, or a `<br>`.
    static func looksLikeHTML(_ text: String) -> Bool {
        let head = text.prefix(sniffLength).lowercased()
        if head.contains("<br>") || head.contains("<br/>") || head.contains("<br />") { return true }
        return ["p", "div", "h1", "h2", "h3", "b", "i", "em", "strong"].contains {
            head.contains("<\($0)>") && head.contains("</\($0)>")
        }
    }

    /// The first element of a document after the XML declaration, comments and whitespace, lowercased without its
    /// namespace prefix; `!doctype html` for an HTML doctype. Nil when the text does not start with markup.
    static func firstElementName(_ text: String) -> String? {
        var s = Substring(text.prefix(8192))
        while true {
            s = s.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
            guard s.hasPrefix("<") else { return nil }
            if s.hasPrefix("<?") {
                guard let end = s.range(of: "?>") else { return nil }
                s = s[end.upperBound...]
            } else if s.hasPrefix("<!--") {
                guard let end = s.range(of: "-->") else { return nil }
                s = s[end.upperBound...]
            } else if s.lowercased().hasPrefix("<!doctype") {
                let decl = s.prefix(while: { $0 != ">" }).lowercased()
                if decl.contains("html") { return "!doctype html" }
                guard let end = s.firstIndex(of: ">") else { return nil }
                s = s[s.index(after: end)...]
            } else {
                let name = s.dropFirst().prefix(while: { !$0.isWhitespace && $0 != ">" && $0 != "/" })
                guard !name.isEmpty else { return nil }
                let local = name.split(separator: ":").last.map(String.init) ?? String(name)
                return local.lowercased()
            }
        }
    }
}
