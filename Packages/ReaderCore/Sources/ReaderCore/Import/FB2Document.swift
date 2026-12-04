import Foundation

// FictionBook 2 (#162): decoding, the document tree and the description (metadata, cover).

/// An element of an FB2 document with its mixed content in document order (text between child elements is kept
/// where it is, unlike `XMLNode`). Names are lowercased without their namespace prefix; attributes keep both the
/// prefixed and the local name (`l:href` and `href`), see `XMLNames`.
final class FB2Element {
    enum Content {
        case text(String)
        case element(FB2Element)
    }

    let name: String
    let attributes: [String: String]
    var content: [Content] = []

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    var elements: [FB2Element] {
        content.compactMap { if case .element(let e) = $0 { return e } else { return nil } }
    }

    func child(_ name: String) -> FB2Element? { elements.first { $0.name == name } }
    func children(_ name: String) -> [FB2Element] { elements.filter { $0.name == name } }

    /// Every descendant element named `name`, in document order.
    func descendants(_ name: String) -> [FB2Element] {
        var out: [FB2Element] = []
        for e in elements {
            if e.name == name { out.append(e) }
            out.append(contentsOf: e.descendants(name))
        }
        return out
    }

    var textContent: String {
        content.map {
            switch $0 {
            case .text(let s): return s
            case .element(let e): return e.textContent
            }
        }.joined()
    }

    /// Text with whitespace runs collapsed to one space and trimmed.
    var collapsedText: String { textContent.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }

    /// The id this element is referenced by (`l:href="#id"`).
    var id: String? { attributes["id"].flatMap { $0.isEmpty ? nil : $0 } }

    /// The target of an `l:href` / `xlink:href` pointing inside the document (`#id` -> `id`).
    var internalTarget: String? {
        guard let href = attributes["href"]?.trimmingCharacters(in: .whitespaces), href.hasPrefix("#"), href.count > 1
        else { return nil }
        return String(href.dropFirst())
    }
}

/// Builds an `FB2Element` tree from the strict or lenient XML reader.
final class FB2TreeBuilder: XMLEventHandler {
    let root = FB2Element(name: "#document", attributes: [:])
    private var stack: [FB2Element]
    private var pendingText = ""
    /// Elements nested deeper than this are flattened into their ancestor (their text is kept).
    static let maxDepth = 200
    private var transparent = 0

    init() { stack = [root] }

    func startElement(_ name: String, attributes: [String: String]) {
        if transparent > 0 || stack.count > Self.maxDepth { transparent += 1; return }
        flushText()
        let element = FB2Element(name: name, attributes: attributes)
        stack[stack.count - 1].content.append(.element(element))
        stack.append(element)
    }

    func endElement(_ name: String) {
        if transparent > 0 { transparent -= 1; return }
        flushText()
        if stack.count > 1 { stack.removeLast() }
    }

    func characters(_ text: String) { pendingText += text }

    func flushText() {
        guard !pendingText.isEmpty else { return }
        stack[stack.count - 1].content.append(.text(pendingText))
        pendingText = ""
    }

    /// The `FictionBook` root of `text`, read strictly or, when the XML is malformed, leniently (whatever can be
    /// recovered). Nil when the document has no `FictionBook` root.
    static func parse(_ text: String) -> FB2Element? {
        let result = XMLReader.parse(text) { FB2TreeBuilder() }
        result.handler.flushText()
        guard let first = result.handler.root.elements.first, first.name == "fictionbook" else { return nil }
        return first
    }
}

// MARK: - Encoding

/// Decodes an FB2 file: a byte-order mark, else the encoding of the XML declaration (UTF-8, Windows-1251,
/// KOI8-R, Windows-1252 / Latin-1, UTF-16), else UTF-8. Bytes that are not valid in the declared (or default)
/// UTF-8 are read as Windows-1251 when they look Cyrillic, else as Windows-1252, so a mislabelled file still reads.
enum FB2Encoding {
    static func decode(_ data: Data) -> (text: String, encoding: String) {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) || bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF])
            || TextEncodingDetector.bomlessUTF16(bytes) != nil {
            let decoded = TextEncodingDetector.decode(data)
            return (decoded.text, decoded.encoding.rawValue)
        }
        switch declaredEncoding(bytes) {
        case "windows-1251", "cp1251", "x-cp1251", "win-1251", "cp-1251":
            return (singleByte(bytes, table: cp1251), "windows-1251")
        case "koi8-r", "koi8r", "koi8":
            return (singleByte(bytes, table: koi8r), "koi8-r")
        case "windows-1252", "cp1252", "iso-8859-1", "iso8859-1", "latin1", "latin-1", "us-ascii", "ascii":
            return (TextEncodingDetector.windows1252(bytes).text, "windows-1252")
        default:
            if let s = String(validatingUTF8Bytes: bytes) { return (s, "utf-8") }
            if looksCyrillic(bytes) { return (singleByte(bytes, table: cp1251), "windows-1251") }
            return (TextEncodingDetector.windows1252(bytes).text, "windows-1252")
        }
    }

    /// The `encoding` of the XML declaration, lowercased; nil without one.
    static func declaredEncoding(_ bytes: [UInt8]) -> String? {
        let head = String(decoding: bytes.prefix(256), as: UTF8.self)
        guard head.drop(while: { $0.isWhitespace }).hasPrefix("<?xml"), let end = head.range(of: "?>") else { return nil }
        let declaration = head[..<end.lowerBound]
        guard let key = declaration.range(of: "encoding") else { return nil }
        var rest = declaration[key.upperBound...].drop(while: { $0.isWhitespace })
        guard rest.first == "=" else { return nil }
        rest = rest.dropFirst().drop(while: { $0.isWhitespace })
        guard let quote = rest.first, quote == "\"" || quote == "'" else { return nil }
        let value = rest.dropFirst().prefix(while: { $0 != quote })
        return value.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Cyrillic text in Windows-1251 is runs of bytes 0xC0–0xFF (whole words); in Windows-1252 text those are
    /// accented letters, mostly alone between ASCII ones.
    static func looksCyrillic(_ bytes: [UInt8]) -> Bool {
        var high = 0, followers = 0
        var previousHigh = false
        for b in bytes.prefix(65_536) {
            let isHigh = b >= 0xC0
            if isHigh { high += 1; if previousHigh { followers += 1 } }
            previousHigh = isHigh
        }
        return high >= 4 && followers * 10 >= high * 6
    }

    static func singleByte(_ bytes: [UInt8], table: [UInt16]) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(bytes.count)
        for b in bytes {
            if b < 0x80 {
                scalars.append(Unicode.Scalar(b))
            } else {
                scalars.append(Unicode.Scalar(table[Int(b) - 0x80]) ?? "\u{FFFD}")
            }
        }
        return String(scalars)
    }

    /// Windows-1251, bytes 0x80–0xFF (0x98 is undefined and kept as U+0098).
    static let cp1251: [UInt16] = [
        0x0402, 0x0403, 0x201A, 0x0453, 0x201E, 0x2026, 0x2020, 0x2021, 0x20AC, 0x2030, 0x0409, 0x2039, 0x040A, 0x040C,
        0x040B, 0x040F, 0x0452, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x0098, 0x2122, 0x0459, 0x203A,
        0x045A, 0x045C, 0x045B, 0x045F, 0x00A0, 0x040E, 0x045E, 0x0408, 0x00A4, 0x0490, 0x00A6, 0x00A7, 0x0401, 0x00A9,
        0x0404, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x0407, 0x00B0, 0x00B1, 0x0406, 0x0456, 0x0491, 0x00B5, 0x00B6, 0x00B7,
        0x0451, 0x2116, 0x0454, 0x00BB, 0x0458, 0x0405, 0x0455, 0x0457,
    ] + Array(UInt16(0x0410)...UInt16(0x044F))

    /// KOI8-R, bytes 0x80–0xFF.
    static let koi8r: [UInt16] = [
        0x2500, 0x2502, 0x250C, 0x2510, 0x2514, 0x2518, 0x251C, 0x2524, 0x252C, 0x2534, 0x253C, 0x2580, 0x2584, 0x2588,
        0x258C, 0x2590, 0x2591, 0x2592, 0x2593, 0x2320, 0x25A0, 0x2219, 0x221A, 0x2248, 0x2264, 0x2265, 0x00A0, 0x2321,
        0x00B0, 0x00B2, 0x00B7, 0x00F7, 0x2550, 0x2551, 0x2552, 0x0451, 0x2553, 0x2554, 0x2555, 0x2556, 0x2557, 0x2558,
        0x2559, 0x255A, 0x255B, 0x255C, 0x255D, 0x255E, 0x255F, 0x2560, 0x2561, 0x0401, 0x2562, 0x2563, 0x2564, 0x2565,
        0x2566, 0x2567, 0x2568, 0x2569, 0x256A, 0x256B, 0x256C, 0x00A9, 0x044E, 0x0430, 0x0431, 0x0446, 0x0434, 0x0435,
        0x0444, 0x0433, 0x0445, 0x0438, 0x0439, 0x043A, 0x043B, 0x043C, 0x043D, 0x043E, 0x043F, 0x044F, 0x0440, 0x0441,
        0x0442, 0x0443, 0x0436, 0x0432, 0x044C, 0x044B, 0x0437, 0x0448, 0x044D, 0x0449, 0x0447, 0x044A, 0x042E, 0x0410,
        0x0411, 0x0426, 0x0414, 0x0415, 0x0424, 0x0413, 0x0425, 0x0418, 0x0419, 0x041A, 0x041B, 0x041C, 0x041D, 0x041E,
        0x041F, 0x042F, 0x0420, 0x0421, 0x0422, 0x0423, 0x0416, 0x0412, 0x042C, 0x042B, 0x0417, 0x0428, 0x042D, 0x0429,
        0x0427, 0x042A,
    ]
}

// MARK: - Binaries

/// The `<binary>` elements of a book (pictures, base64), decoded on demand.
struct FB2Binaries {
    private var raw: [String: (contentType: String, base64: String)] = [:]

    init(_ root: FB2Element) {
        for binary in root.children("binary") {
            guard let id = binary.id, raw[id] == nil else { continue }
            raw[id] = ((binary.attributes["content-type"] ?? "").trimmingCharacters(in: .whitespaces).lowercased(),
                       binary.textContent)
        }
    }

    /// The picture with this id and its media type, nil when the book has no such binary or it is not base64.
    func image(_ id: String) -> (data: Data, mediaType: String)? {
        guard let entry = raw[id],
              let data = Data(base64Encoded: entry.base64, options: .ignoreUnknownCharacters), !data.isEmpty else {
            return nil
        }
        return (data, Self.mediaType(declared: entry.contentType, data: data))
    }

    /// The declared type, else one sniffed from the bytes (many books leave `content-type` empty or wrong).
    static func mediaType(declared: String, data: Data) -> String {
        let b = [UInt8](data.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.starts(with: [0xFF, 0xD8]) { return "image/jpeg" }
        if b.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if b.count >= 12, b.starts(with: Array("RIFF".utf8)), Array(b[8..<12]) == Array("WEBP".utf8) { return "image/webp" }
        if declared == "image/jpg" || declared == "image/pjpeg" { return "image/jpeg" }
        return declared.hasPrefix("image/") ? declared : "application/octet-stream"
    }
}

// MARK: - Description

/// What `<description>` says about the book: `title-info` (title, authors, series, language, annotation,
/// coverpage), `publish-info` (publisher, year, ISBN) and `document-info`.
struct FB2Description {
    var metadata: BookMetadata
    var details: EPUBDetails
    /// The binary id of the coverpage image.
    var coverID: String?

    init(_ root: FB2Element, fallbackTitle: String) {
        let description = root.child("description")
        let titleInfo = description?.child("title-info")
        let publishInfo = description?.child("publish-info")
        let documentInfo = description?.child("document-info")

        let title = Self.nonEmpty(titleInfo?.child("book-title")?.collapsedText)
            ?? Self.nonEmpty(publishInfo?.child("book-name")?.collapsedText) ?? fallbackTitle
        var creators = (titleInfo?.children("author") ?? []).compactMap { Self.person($0, role: "aut") }
        creators += (titleInfo?.children("translator") ?? []).compactMap { Self.person($0, role: "trl") }
        let language = Self.nonEmpty(titleInfo?.child("lang")?.collapsedText)

        var details = EPUBDetails(title: title, creators: creators)
        details.language = language
        details.description = titleInfo?.child("annotation").flatMap { Self.nonEmpty(Self.plainText($0)) }
        details.publisher = Self.nonEmpty(publishInfo?.child("publisher")?.collapsedText)
        let dates = [publishInfo?.child("year")?.collapsedText, titleInfo?.child("date")?.attributes["value"],
                     titleInfo?.child("date")?.collapsedText]
        details.year = dates.compactMap { $0.flatMap(EPUBMetadataReader.year(from:)) }.first
        if let isbn = publishInfo?.child("isbn")?.collapsedText {
            details.isbn = EPUBMetadataReader.isbn(from: [(scheme: "ISBN", value: isbn)])
        }
        let sequences = (titleInfo?.children("sequence") ?? []) + (publishInfo?.children("sequence") ?? [])
        if let sequence = sequences.first(where: { Self.nonEmpty($0.attributes["name"]) != nil }) {
            details.series = BookSeries(name: Self.nonEmpty(sequence.attributes["name"])!,
                                        index: sequence.attributes["number"].flatMap(EPUBMetadataReader.seriesIndex))
        }
        self.details = details

        var identifiers: [BookIdentifier] = []
        if let isbn = details.isbn { identifiers.append(BookIdentifier(scheme: "ISBN", value: isbn)) }
        if let id = Self.nonEmpty(documentInfo?.child("id")?.collapsedText) {
            identifiers.append(BookIdentifier(scheme: "FB2", value: id))
        }
        metadata = BookMetadata(title: title, authors: details.authors, language: language, identifiers: identifiers)
        coverID = titleInfo?.child("coverpage")?.descendants("image").lazy.compactMap(\.internalTarget).first
    }

    /// "First Middle Last" (else the nickname), with "Last, First Middle" as its sort form.
    static func person(_ element: FB2Element, role: String) -> BookCreator? {
        func part(_ name: String) -> String? { nonEmpty(element.child(name)?.collapsedText) }
        let first = part("first-name"), middle = part("middle-name"), last = part("last-name")
        let given = [first, middle].compactMap { $0 }.joined(separator: " ")
        let full = [first, middle, last].compactMap { $0 }.joined(separator: " ")
        if !full.isEmpty {
            let fileAs = last.map { given.isEmpty ? $0 : "\($0), \(given)" }
            return BookCreator(name: full, fileAs: fileAs, role: role)
        }
        if let nickname = part("nickname") { return BookCreator(name: nickname, role: role) }
        // An author given as plain text (not schema-valid, but seen in the wild).
        return nonEmpty(element.collapsedText).map { BookCreator(name: $0, role: role) }
    }

    /// The paragraphs of an annotation, separated by a blank line.
    static func plainText(_ element: FB2Element) -> String {
        var paragraphs: [String] = []
        func walk(_ e: FB2Element) {
            let blockChildren = e.elements.filter { ["p", "v", "subtitle", "text-author", "poem", "stanza", "cite",
                                                     "epigraph", "title"].contains($0.name) }
            if blockChildren.isEmpty {
                if let text = nonEmpty(e.collapsedText) { paragraphs.append(text) }
            } else {
                blockChildren.forEach(walk)
            }
        }
        walk(element)
        return paragraphs.joined(separator: "\n\n")
    }

    static func nonEmpty(_ s: String?) -> String? { EPUBMetadataReader.nonEmpty(s) }
}
