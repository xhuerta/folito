import Foundation

/// A Mobipocket index (INDX): a main record with the tag table (TAGX), then data records whose entries are an
/// identifier and tagged values, then CNCX records holding the strings the entries point to. KF8 keeps its
/// skeleton, fragment and NCX tables in indexes; Mobipocket 6 books its NCX.
struct MOBIIndex {
    struct Entry {
        var ident: [UInt8]
        var tags: [Int: [Int]]

        func value(_ tag: Int, _ k: Int = 0) -> Int? {
            guard let values = tags[tag], k < values.count else { return nil }
            return values[k]
        }
    }

    var entries: [Entry] = []
    /// CNCX strings by offset (record k adds k * 0x10000).
    var strings: [Int: String] = [:]

    static let maxRecords = 4096
    static let maxEntries = 200_000

    init(_ pdb: PalmDatabase, at index: Int, codec: MOBITextCodec) throws {
        let main = Array(pdb.record(index))
        guard Bytes.has(main, "INDX", at: 0), let headerLength = Bytes.u32(main, 4).map(Int.init),
              let recordCount = Bytes.u32(main, 24).map(Int.init), recordCount <= Self.maxRecords,
              let cncxCount = Bytes.u32(main, 52).map(Int.init), cncxCount <= Self.maxRecords else {
            throw BookImportError.damagedFile
        }
        var tagxStart = headerLength
        if !Bytes.has(main, "TAGX", at: tagxStart), let declared = Bytes.u32(main, 180).map(Int.init) { tagxStart = declared }
        guard Bytes.has(main, "TAGX", at: tagxStart), let tagxLength = Bytes.u32(main, tagxStart + 4).map(Int.init),
              let controlBytes = Bytes.u32(main, tagxStart + 8).map(Int.init), controlBytes <= 8,
              tagxStart + tagxLength <= main.count else { throw BookImportError.damagedFile }
        var tagTable: [(tag: Int, perEntry: Int, mask: UInt8, end: Bool)] = []
        var k = tagxStart + 12
        while k + 4 <= tagxStart + tagxLength {
            tagTable.append((Int(main[k]), Int(main[k + 1]), main[k + 2], main[k + 3] == 1))
            k += 4
        }

        // CNCX: one varint length and the string, repeated.
        for c in 0..<cncxCount {
            let record = Array(pdb.record(index + recordCount + 1 + c))
            var pos = 0
            while pos < record.count, record[pos] != 0 {
                let start = pos
                guard let (length, used) = Self.varint(record, at: pos) else { break }
                pos += used
                guard pos + length <= record.count else { break }
                strings[start + c * 0x10000] = codec.decode(record[pos..<pos + length])
                pos += length
            }
        }

        for r in stride(from: 1, through: recordCount, by: 1) {
            let data = Array(pdb.record(index + r))
            guard Bytes.has(data, "INDX", at: 0), let idxt = Bytes.u32(data, 20).map(Int.init),
                  let count = Bytes.u32(data, 24).map(Int.init), Bytes.has(data, "IDXT", at: idxt),
                  idxt + 4 + count * 2 <= data.count else { throw BookImportError.damagedFile }
            var starts: [Int] = (0..<count).map { Int(Bytes.u16(data, idxt + 4 + $0 * 2)!) }
            starts.append(idxt)
            for j in 0..<count {
                let start = starts[j], end = starts[j + 1]
                guard start < end, end <= data.count else { throw BookImportError.damagedFile }
                let identLength = Int(data[start])
                guard start + 1 + identLength <= end else { throw BookImportError.damagedFile }
                let ident = Array(data[(start + 1)..<(start + 1 + identLength)])
                let tags = try Self.tagValues(data, from: start + 1 + identLength, to: end,
                                              controlBytes: controlBytes, table: tagTable)
                entries.append(Entry(ident: ident, tags: tags))
                guard entries.count <= Self.maxEntries else { throw BookImportError.damagedFile }
            }
        }
    }

    /// The tagged values of one entry: control bytes say which tags are present and how many values each has.
    static func tagValues(_ data: [UInt8], from start: Int, to end: Int, controlBytes: Int,
                          table: [(tag: Int, perEntry: Int, mask: UInt8, end: Bool)]) throws -> [Int: [Int]] {
        guard start + controlBytes <= end else { throw BookImportError.damagedFile }
        var present: [(tag: Int, count: Int?, byteCount: Int?, perEntry: Int)] = []
        var controlIndex = 0
        var pos = start + controlBytes
        for entry in table {
            if entry.end { controlIndex += 1; continue }
            guard controlIndex < controlBytes, entry.mask != 0 else { continue }
            var value = data[start + controlIndex] & entry.mask
            guard value != 0 else { continue }
            if value == entry.mask {
                if entry.mask.nonzeroBitCount > 1 {
                    guard let (bytes, used) = varint(data, at: pos, end: end) else { throw BookImportError.damagedFile }
                    pos += used
                    present.append((entry.tag, nil, bytes, entry.perEntry))
                } else {
                    present.append((entry.tag, 1, nil, entry.perEntry))
                }
            } else {
                var mask = entry.mask
                while mask & 1 == 0 { mask >>= 1; value >>= 1 }
                present.append((entry.tag, Int(value), nil, entry.perEntry))
            }
        }
        var out: [Int: [Int]] = [:]
        for p in present {
            var values: [Int] = []
            if let count = p.count {
                for _ in 0..<(count * p.perEntry) {
                    guard let (v, used) = varint(data, at: pos, end: end) else { throw BookImportError.damagedFile }
                    pos += used
                    values.append(v)
                }
            } else if let byteCount = p.byteCount {
                var consumed = 0
                while consumed < byteCount {
                    guard let (v, used) = varint(data, at: pos, end: end) else { throw BookImportError.damagedFile }
                    pos += used
                    consumed += used
                    values.append(v)
                }
            }
            out[p.tag] = values
        }
        return out
    }

    /// A forward varint: 7 bits per byte, most significant first, the last byte marked with the high bit.
    static func varint(_ data: [UInt8], at start: Int, end: Int? = nil) -> (value: Int, used: Int)? {
        let limit = min(end ?? data.count, data.count)
        var value = 0
        var pos = start
        while pos < limit, pos - start < 5 {
            let b = data[pos]
            value = value << 7 | Int(b & 0x7F)
            pos += 1
            if b & 0x80 != 0 { return (value, pos - start) }
        }
        return nil
    }

    /// Kindle's base-32 numbers (`kindle:pos:fid:0001:off:000000000A`, `kindle:embed:000B`): digits 0-9 and A-V.
    static func base32<S: Sequence>(_ digits: S) -> Int? where S.Element == UInt8 {
        var value = 0
        var any = false
        for d in digits {
            let v: Int
            switch d {
            case 0x30...0x39: v = Int(d) - 0x30
            case 0x41...0x56: v = Int(d) - 0x41 + 10
            case 0x61...0x76: v = Int(d) - 0x61 + 10
            default: return nil
            }
            guard value < Int.max >> 6 else { return nil }
            value = value * 32 + v
            any = true
        }
        return any ? value : nil
    }
}

/// One entry of a book's NCX index (its table of contents).
struct MOBINCXEntry: Equatable {
    var label: String
    /// Hierarchy level, 0 for the top.
    var level: Int
    /// Mobipocket 6: the byte position in the text (a `filepos`).
    var position: Int?
    /// KF8: the fragment and the offset in it (`kindle:pos:fid:...:off:...`).
    var fragment: (fid: Int, offset: Int)?

    static func == (a: MOBINCXEntry, b: MOBINCXEntry) -> Bool {
        a.label == b.label && a.level == b.level && a.position == b.position
            && a.fragment?.fid == b.fragment?.fid && a.fragment?.offset == b.fragment?.offset
    }

    /// The entries of the NCX index at `index`; empty when it cannot be read (the book then takes its headings).
    static func read(_ pdb: PalmDatabase, at index: Int?, codec: MOBITextCodec) -> [MOBINCXEntry] {
        guard let index, let ncx = try? MOBIIndex(pdb, at: index, codec: codec) else { return [] }
        return ncx.entries.compactMap { e in
            guard let labelOffset = e.value(3), let label = ncx.strings[labelOffset] else { return nil }
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            var entry = MOBINCXEntry(label: trimmed, level: max(0, min(e.value(4) ?? 0, 16)))
            if let fid = e.value(6, 0), let offset = e.value(6, 1) {
                entry.fragment = (fid, offset)
            } else if let position = e.value(1) {
                entry.position = position
            } else {
                return nil
            }
            return entry
        }
    }
}
