import Foundation

// The binary layers of a Mobipocket / Kindle book (#162): the Palm database (PDB) that holds the records, the
// PalmDOC and MOBI headers of record 0, EXTH metadata, and the text compressions (none, PalmDOC LZ77, HUFF/CDIC).
// Every read is bounds-checked: a truncated or corrupt file throws `BookImportError.damagedFile`, never traps.

/// A Palm database: a 78-byte header, a record list, and the records.
struct PalmDatabase {
    let bytes: [UInt8]
    /// The database name (32 bytes, NUL-terminated), as Latin-1.
    let name: String
    /// Type and creator: "BOOKMOBI" for Mobipocket / Kindle, "TEXtREAd" for PalmDOC.
    let ident: String
    /// Start offset of each record; a record ends where the next starts (the last one at the end of the file).
    let offsets: [Int]

    static let headerLength = 78

    init(_ bytes: [UInt8]) throws {
        guard bytes.count >= Self.headerLength else { throw BookImportError.damagedFile }
        self.bytes = bytes
        let rawName = bytes[0..<32].prefix { $0 != 0 }
        name = String(decoding: rawName.map { $0 < 0x80 ? $0 : 0x3F }, as: UTF8.self)
        ident = String(decoding: bytes[60..<68], as: UTF8.self)
        let count = Int(Bytes.u16(bytes, 76) ?? 0)
        guard count > 0, Self.headerLength + count * 8 <= bytes.count else { throw BookImportError.damagedFile }
        var offsets: [Int] = []
        offsets.reserveCapacity(count)
        var previous = Self.headerLength + count * 8
        for i in 0..<count {
            let offset = Int(Bytes.u32(bytes, Self.headerLength + i * 8) ?? 0)
            // Offsets go up; one past the end of the file means the file was cut there.
            guard offset >= previous || (i == 0 && offset >= Self.headerLength) else { throw BookImportError.damagedFile }
            offsets.append(offset)
            previous = offset
        }
        self.offsets = offsets
    }

    var count: Int { offsets.count }

    /// Record `i`; empty when it does not exist or lies past the end of a truncated file.
    func record(_ i: Int) -> ArraySlice<UInt8> {
        guard i >= 0, i < offsets.count else { return [] }
        let start = offsets[i]
        let end = i + 1 < offsets.count ? offsets[i + 1] : bytes.count
        guard start < end, end <= bytes.count else { return [] }
        return bytes[start..<end]
    }

    /// Whether record `i` is complete in the file.
    func hasRecord(_ i: Int) -> Bool {
        guard i >= 0, i < offsets.count else { return false }
        let end = i + 1 < offsets.count ? offsets[i + 1] : bytes.count
        return offsets[i] <= end && end <= bytes.count
    }
}

/// Big-endian reads that return nil past the end instead of trapping. Indices are absolute (slices keep theirs).
enum Bytes {
    static func u16<C: RandomAccessCollection>(_ b: C, _ at: Int) -> UInt16? where C.Element == UInt8, C.Index == Int {
        guard at >= b.startIndex, at + 2 <= b.endIndex else { return nil }
        return UInt16(b[at]) << 8 | UInt16(b[at + 1])
    }

    static func u32<C: RandomAccessCollection>(_ b: C, _ at: Int) -> UInt32? where C.Element == UInt8, C.Index == Int {
        guard at >= b.startIndex, at + 4 <= b.endIndex else { return nil }
        return UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3])
    }

    /// Whether `b` holds `ascii` at `at`.
    static func has<C: RandomAccessCollection>(_ b: C, _ ascii: String, at: Int) -> Bool where C.Element == UInt8, C.Index == Int {
        let m = Array(ascii.utf8)
        guard at >= b.startIndex, at + m.count <= b.endIndex else { return false }
        for (k, c) in m.enumerated() where b[at + k] != c { return false }
        return true
    }
}

/// "No record" in MOBI header fields.
let mobiNullIndex: UInt32 = 0xFFFF_FFFF

/// Record 0 of a text part (or the KF8 header after a BOUNDARY record): the PalmDOC header and, in a Mobipocket
/// book, the MOBI header and its EXTH block. Offsets in the comments are from the start of the record.
struct MOBIHeader {
    /// The record this header is in (0, or the record after BOUNDARY for the KF8 part of a combined file).
    let recordIndex: Int
    /// 1 none, 2 PalmDOC, 17480 ("DH") HUFF/CDIC (offset 0).
    let compression: UInt16
    /// Uncompressed text length (offset 4).
    let textLength: Int
    /// Text records, right after this one (offset 8).
    let textRecordCount: Int
    /// Not 0 when the book is encrypted (DRM; offset 12). Always 0 for PalmDOC, whose field means something else.
    let encryption: UInt16
    /// A MOBI header follows the PalmDOC header ("MOBI" at 16).
    let isMOBI: Bool
    /// Length of the MOBI header, from offset 16 (offset 20).
    let headerLength: Int
    /// 1252 (Windows-1252) or 65001 (UTF-8) (offset 28).
    let encoding: UInt32
    /// File version: 6 for Mobipocket, 8 for KF8 (offset 36).
    let version: UInt32
    /// The book's full name (offsets 84 / 88).
    let fullName: String?
    /// First image (resource) record, relative to this record (offset 108).
    let firstImage: UInt32
    /// HUFF record and HUFF + CDIC record count, relative to this record (offsets 112 / 116).
    let huffRecord: UInt32
    let huffCount: UInt32
    /// Bit 0: multibyte overlap bytes; each further bit: one trailing entry at the end of every text record (offset 242).
    let extraFlags: UInt16
    /// FDST record and flow count (KF8; offsets 192 / 196).
    let fdst: UInt32
    let fdstCount: UInt32
    /// NCX, fragment (div) and skeleton indexes (offsets 244, 248, 252).
    let ncxIndex: UInt32
    let fragmentIndex: UInt32
    let skeletonIndex: UInt32
    let exth: EXTH

    init(_ record: ArraySlice<UInt8>, recordIndex: Int, isPalmDOC: Bool) throws {
        let b = Array(record)
        guard b.count >= 16, let compression = Bytes.u16(b, 0), let textLength = Bytes.u32(b, 4),
              let count = Bytes.u16(b, 8) else { throw BookImportError.damagedFile }
        self.recordIndex = recordIndex
        self.compression = compression
        self.textLength = Int(textLength)
        self.textRecordCount = Int(count)
        isMOBI = !isPalmDOC && Bytes.has(b, "MOBI", at: 16)
        encryption = isPalmDOC ? 0 : (Bytes.u16(b, 12) ?? 0)
        guard isMOBI else {
            headerLength = 0; encoding = 1252; version = 0; fullName = nil; firstImage = mobiNullIndex
            huffRecord = mobiNullIndex; huffCount = 0; extraFlags = 0; fdst = mobiNullIndex; fdstCount = 0
            ncxIndex = mobiNullIndex; fragmentIndex = mobiNullIndex; skeletonIndex = mobiNullIndex; exth = EXTH()
            return
        }
        let length = Int(Bytes.u32(b, 20) ?? 0)
        headerLength = length
        // Fields past the end of the MOBI header (older, shorter headers) do not exist.
        func field(_ offset: Int) -> UInt32 {
            guard offset + 4 <= 16 + length else { return mobiNullIndex }
            return Bytes.u32(b, offset) ?? mobiNullIndex
        }
        encoding = Bytes.u32(b, 28) ?? 1252
        version = Bytes.u32(b, 36) ?? 0
        firstImage = field(108)
        huffRecord = field(112)
        huffCount = field(116) == mobiNullIndex ? 0 : field(116)
        extraFlags = length >= 0xE4 && length <= 1024 ? (Bytes.u16(b, 0xF2) ?? 0) : 0
        let isKF8 = version >= 8
        fdst = isKF8 ? field(0xC0) : mobiNullIndex
        fdstCount = isKF8 ? (field(0xC4) == mobiNullIndex ? 0 : field(0xC4)) : 0
        ncxIndex = field(0xF4)
        fragmentIndex = isKF8 ? field(0xF8) : mobiNullIndex
        skeletonIndex = isKF8 ? field(0xFC) : mobiNullIndex

        let codec: MOBITextCodec = encoding == 65001 ? .utf8 : .windows1252
        if let offset = Bytes.u32(b, 84), let nameLength = Bytes.u32(b, 88), nameLength > 0, nameLength < 4096,
           Int(offset) + Int(nameLength) <= b.count {
            let name = codec.decode(b[Int(offset)..<Int(offset) + Int(nameLength)])
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            fullName = name.isEmpty ? nil : name
        } else {
            fullName = nil
        }
        let exthFlags = field(0x80)
        exth = exthFlags != mobiNullIndex && exthFlags & 0x40 != 0 ? EXTH(b, at: 16 + length) : EXTH()
    }

    var codec: MOBITextCodec { encoding == 65001 ? .utf8 : .windows1252 }
    var isKF8: Bool { isMOBI && version >= 8 }

    /// The absolute record index of a field relative to this record (resource and index numbers in a KF8 part
    /// count from the KF8 header; joint files may wrap around to records before it), or nil.
    func absolute(_ relative: UInt32, in pdb: PalmDatabase) -> Int? {
        guard relative != mobiNullIndex else { return nil }
        let index = Int(UInt32(truncatingIfNeeded: recordIndex) &+ relative)
        return index < pdb.count ? index : nil
    }
}

/// The text encodings a MOBI header names.
enum MOBITextCodec {
    case utf8
    case windows1252

    func decode<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        switch self {
        case .utf8: return String(decoding: bytes, as: UTF8.self)
        case .windows1252: return TextEncodingDetector.windows1252(Array(bytes)).text
        }
    }
}

/// The EXTH block: typed metadata records (100 author, 503 title, 201 cover offset, ...).
struct EXTH {
    private(set) var records: [UInt32: [[UInt8]]] = [:]

    init() {}

    init(_ b: [UInt8], at start: Int) {
        guard Bytes.has(b, "EXTH", at: start), let count = Bytes.u32(b, start + 8) else { return }
        var pos = start + 12
        for _ in 0..<min(Int(count), 4096) {
            guard let type = Bytes.u32(b, pos), let size = Bytes.u32(b, pos + 4), size >= 8,
                  pos + Int(size) <= b.count else { return }
            records[type, default: []].append(Array(b[(pos + 8)..<(pos + Int(size))]))
            pos += Int(size)
        }
    }

    /// The string values of a record type, trimmed, empty ones left out.
    func strings(_ type: UInt32, codec: MOBITextCodec) -> [String] {
        (records[type] ?? []).compactMap {
            let s = codec.decode($0).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            return s.isEmpty ? nil : s
        }
    }

    func string(_ type: UInt32, codec: MOBITextCodec) -> String? { strings(type, codec: codec).first }

    /// A numeric record (1, 2 or 4 bytes, big-endian); nil when missing or "none" (0xFFFFFFFF).
    func number(_ type: UInt32) -> UInt32? {
        guard let raw = records[type]?.first, (1...4).contains(raw.count) else { return nil }
        let value = raw.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return value == mobiNullIndex ? nil : value
    }

    static let author: UInt32 = 100
    static let publisher: UInt32 = 101
    static let description: UInt32 = 103
    static let isbn: UInt32 = 104
    static let subject: UInt32 = 105
    static let publishingDate: UInt32 = 106
    static let asin: UInt32 = 113
    /// The KF8 header's record number in a combined (KF7 + KF8) file.
    static let kf8Boundary: UInt32 = 121
    static let coverOffset: UInt32 = 201
    static let thumbnailOffset: UInt32 = 202
    static let updatedTitle: UInt32 = 503
    static let language: UInt32 = 524
}

// MARK: - Text records

enum MOBIText {
    /// Larger texts are refused (`BookImportError.fileTooLarge`); a HUFF/CDIC dictionary can expand a small file a lot.
    static let maxTextBytes = 64 * 1024 * 1024

    /// The book's text: the text records after `header`, without their trailing entries, decompressed and joined.
    static func read(_ pdb: PalmDatabase, header: MOBIHeader) throws -> [UInt8] {
        guard header.textRecordCount > 0 else { throw BookImportError.noText }
        let decompress: (ArraySlice<UInt8>) throws -> [UInt8]
        switch header.compression {
        case 1: decompress = { Array($0) }
        case 2: decompress = { try PalmDOC.decompress($0) }
        case 17480:
            var huff = try HuffCDIC(pdb, header: header)
            decompress = { try huff.decompress($0) }
        default:
            throw BookImportError.unsupportedFormat(.mobi)
        }
        var out: [UInt8] = []
        out.reserveCapacity(min(header.textLength, maxTextBytes))
        for i in 1...header.textRecordCount {
            let index = header.recordIndex + i
            guard pdb.hasRecord(index) else { throw BookImportError.damagedFile }
            let record = stripTrailingEntries(pdb.record(index), flags: header.extraFlags)
            out += try decompress(record)
            guard out.count <= maxTextBytes else { throw BookImportError.fileTooLarge }
        }
        // Records can be padded past the declared length.
        if header.textLength > 0, out.count > header.textLength { out.removeLast(out.count - header.textLength) }
        return out
    }

    /// A text record without the entries kindlegen appends to it: one per set bit above bit 0 of `flags` (TBS
    /// indexing and the like, each ending in its own size, read backwards), then the multibyte overlap (bit 0).
    static func stripTrailingEntries(_ record: ArraySlice<UInt8>, flags: UInt16) -> ArraySlice<UInt8> {
        var end = record.endIndex
        var f = flags >> 1
        while f != 0 {
            if f & 1 != 0 {
                // Size of the entry: a backward varint whose first byte (lowest address) has the high bit set.
                var size = 0, shift = 0, k = end
                while k > record.startIndex {
                    k -= 1
                    let v = record[k]
                    size |= Int(v & 0x7F) << shift
                    shift += 7
                    if v & 0x80 != 0 || shift >= 28 { break }
                }
                end = max(record.startIndex, end - size)
            }
            f >>= 1
        }
        if flags & 1 != 0, end > record.startIndex {
            end = max(record.startIndex, end - (Int(record[end - 1] & 3) + 1))
        }
        return record[record.startIndex..<end]
    }
}

/// PalmDOC LZ77: literal bytes, literal runs (1-8), space + character pairs and back-references of 3-10 bytes.
enum PalmDOC {
    static func decompress(_ input: ArraySlice<UInt8>) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(input.count * 2)
        var p = input.startIndex
        while p < input.endIndex {
            let c = input[p]
            p += 1
            switch c {
            case 1...8:
                let end = min(p + Int(c), input.endIndex)
                out += input[p..<end]
                p = end
            case 0, 9...0x7F:
                out.append(c)
            case 0xC0...0xFF:
                out.append(0x20)
                out.append(c ^ 0x80)
            default:
                guard p < input.endIndex else { return out }
                let pair = Int(c) << 8 | Int(input[p])
                p += 1
                let distance = (pair >> 3) & 0x7FF
                let length = (pair & 7) + 3
                guard distance >= 1, distance <= out.count else { throw BookImportError.damagedFile }
                for _ in 0..<length { out.append(out[out.count - distance]) }
            }
        }
        return out
    }
}

/// Mobipocket's Huffman compression: the HUFF record holds the code tables, the CDIC records the phrase
/// dictionary; a phrase is either literal or itself compressed (expanded once, on first use).
struct HuffCDIC {
    private var codeTable: [(length: Int, terminal: Bool, maxCode: UInt64)] = []
    private var minCodes: [UInt64] = []
    private var maxCodes: [UInt64] = []
    private enum Phrase { case raw([UInt8]), expanded([UInt8]), expanding }
    private var phrases: [Phrase] = []

    init(_ pdb: PalmDatabase, header: MOBIHeader) throws {
        guard let first = header.absolute(header.huffRecord, in: pdb), header.huffCount >= 2 else {
            throw BookImportError.damagedFile
        }
        let huff = Array(pdb.record(first))
        guard Bytes.has(huff, "HUFF", at: 0), Bytes.u32(huff, 4) == 24,
              let off1 = Bytes.u32(huff, 8).map(Int.init), let off2 = Bytes.u32(huff, 12).map(Int.init),
              off1 + 256 * 4 <= huff.count, off2 + 64 * 4 <= huff.count else { throw BookImportError.damagedFile }
        for i in 0..<256 {
            let v = Bytes.u32(huff, off1 + i * 4)!
            let length = Int(v & 0x1F)
            guard length != 0 else { throw BookImportError.damagedFile }
            let maxCode = ((UInt64(v >> 8) + 1) << UInt64(32 - length)) &- 1
            codeTable.append((length, v & 0x80 != 0, maxCode))
        }
        minCodes = [0]
        maxCodes = [0]
        for length in 1...32 {
            let lo = UInt64(Bytes.u32(huff, off2 + (length - 1) * 8)!)
            let hi = UInt64(Bytes.u32(huff, off2 + (length - 1) * 8 + 4)!)
            minCodes.append(lo << UInt64(32 - length))
            maxCodes.append(((hi + 1) << UInt64(32 - length)) &- 1)
        }
        for k in 1..<Int(header.huffCount) {
            let cdic = Array(pdb.record(first + k))
            guard Bytes.has(cdic, "CDIC", at: 0), Bytes.u32(cdic, 4) == 16, let total = Bytes.u32(cdic, 8),
                  let bits = Bytes.u32(cdic, 12), bits <= 16 else { throw BookImportError.damagedFile }
            let n = min(1 << Int(bits), max(0, Int(total) - phrases.count))
            for j in 0..<n {
                guard let off = Bytes.u16(cdic, 16 + j * 2).map(Int.init), let blen = Bytes.u16(cdic, 16 + off) else {
                    throw BookImportError.damagedFile
                }
                let start = 18 + off, end = start + Int(blen & 0x7FFF)
                guard end <= cdic.count else { throw BookImportError.damagedFile }
                let bytes = Array(cdic[start..<end])
                phrases.append(blen & 0x8000 != 0 ? .expanded(bytes) : .raw(bytes))
            }
        }
    }

    mutating func decompress(_ data: ArraySlice<UInt8>) throws -> [UInt8] {
        try unpack(Array(data), depth: 0)
    }

    private mutating func unpack(_ input: [UInt8], depth: Int) throws -> [UInt8] {
        guard depth < 32 else { throw BookImportError.damagedFile }
        var bitsLeft = input.count * 8
        let data = input + [UInt8](repeating: 0, count: 8)
        func window(_ pos: Int) -> UInt64 {
            var x: UInt64 = 0
            for k in 0..<8 { x = x << 8 | UInt64(data[pos + k]) }
            return x
        }
        var pos = 0
        var x = window(0)
        var n = 32
        var out: [UInt8] = []
        while true {
            if n <= 0 {
                pos += 4
                guard pos + 8 <= data.count else { break }
                x = window(pos)
                n += 32
            }
            let code = (x >> UInt64(n)) & 0xFFFF_FFFF
            var (length, terminal, maxCode) = codeTable[Int(code >> 24)]
            if !terminal {
                while length < 32, code < minCodes[length] { length += 1 }
                maxCode = maxCodes[length]
            }
            n -= length
            bitsLeft -= length
            if bitsLeft < 0 { break }
            guard maxCode >= code else { throw BookImportError.damagedFile }
            let r = Int((maxCode - code) >> UInt64(32 - length))
            guard r < phrases.count else { throw BookImportError.damagedFile }
            switch phrases[r] {
            case .expanded(let bytes):
                out += bytes
            case .raw(let bytes):
                phrases[r] = .expanding
                let expanded = try unpack(bytes, depth: depth + 1)
                phrases[r] = .expanded(expanded)
                out += expanded
            case .expanding:
                throw BookImportError.damagedFile  // a phrase made of itself
            }
            guard out.count <= MOBIText.maxTextBytes else { throw BookImportError.fileTooLarge }
        }
        return out
    }
}
