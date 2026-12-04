import Foundation

/// The text of a Mobipocket / KF8 book as HTML documents the lenient HTML path reads (#162), with its NCX table
/// of contents pointing into them. Kindle's own references are rewritten into ordinary HTML:
/// - Mobipocket 6 (KF7): `<a filepos=N>` links become `href="partK.html#fileposN"` with an empty `<a id>` inserted
///   at byte N; `<img recindex=N>` becomes `src` of the Nth image record; `<mbp:pagebreak>` splits the text into
///   documents.
/// - KF8: the skeletons and fragments (SKEL / FRAG indexes over the first FDST flow) are put back together into
///   one XHTML document per skeleton; `kindle:pos:fid:F:off:O` links point at an `<a id>` inserted at that
///   position; `kindle:embed:N` images name the Nth resource record.
struct MOBIContent {
    struct Document: Equatable {
        var path: String
        var html: String
    }

    struct TOCEntry: Equatable {
        var label: String
        var depth: Int
        /// The document and the id in it (nil: the document's start).
        var path: String
        var fragment: String?
    }

    var documents: [Document]
    var toc: [TOCEntry]
}

enum MOBIMarkup {
    // MARK: - Tags

    /// Ranges of the tags (`<x …>`, `</x>`, `<!…>`, `<?…>`) in markup bytes, in order.
    static func tagRanges(_ b: [UInt8]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 0
        while i < b.count {
            if b[i] == 0x3C, i + 1 < b.count, isTagStart(b[i + 1]) {
                var j = i + 1
                while j < b.count, b[j] != 0x3E { j += 1 }
                let end = min(j + 1, b.count)
                out.append(i..<end)
                i = end
            } else {
                i += 1
            }
        }
        return out
    }

    static func isTagStart(_ c: UInt8) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2F || c == 0x21 || c == 0x3F
    }

    /// The tag `pos` falls strictly inside (after its `<`, before its end), if any.
    static func tag(containing pos: Int, in tags: [Range<Int>]) -> Range<Int>? {
        var lo = 0, hi = tags.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tags[mid].lowerBound < pos { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let candidate = tags[lo - 1]
        return candidate.lowerBound < pos && pos < candidate.upperBound ? candidate : nil
    }

    static func lowercased(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c + 0x20 : c }

    /// Whether `b[at...]` starts with the lowercase ASCII `word`, in any letter case.
    static func matches(_ b: ArraySlice<UInt8>, _ word: [UInt8], at: Int) -> Bool {
        guard at >= b.startIndex, at + word.count <= b.endIndex else { return false }
        for (k, c) in word.enumerated() where lowercased(b[at + k]) != c { return false }
        return true
    }

    static let pageBreak = Array("mbp:pagebreak".utf8)

    static func isPageBreak(_ tag: ArraySlice<UInt8>) -> Bool {
        let start = tag.startIndex + (tag.count > 1 && tag[tag.startIndex + 1] == 0x2F ? 2 : 1)
        return matches(tag, pageBreak, at: start)
    }

    static func isLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
    static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C }

    /// The attribute `name` starting at `at` in a tag: its numeric value and where the attribute ends. Values may
    /// be quoted or bare (`filepos=0000012345`).
    static func numericAttribute(_ tag: ArraySlice<UInt8>, name: [UInt8], at: Int) -> (value: Int, end: Int)? {
        guard matches(tag, name, at: at), at == tag.startIndex || !isLetter(tag[at - 1]) else { return nil }
        var k = at + name.count
        while k < tag.endIndex, isSpace(tag[k]) { k += 1 }
        guard k < tag.endIndex, tag[k] == 0x3D else { return nil }
        k += 1
        while k < tag.endIndex, isSpace(tag[k]) { k += 1 }
        var quote: UInt8?
        if k < tag.endIndex, tag[k] == 0x22 || tag[k] == 0x27 { quote = tag[k]; k += 1 }
        var value = 0
        var digits = 0
        while k < tag.endIndex, tag[k] >= 0x30, tag[k] <= 0x39, digits < 12 {
            value = value * 10 + Int(tag[k] - 0x30)
            digits += 1
            k += 1
        }
        guard digits > 0 else { return nil }
        if let quote, k < tag.endIndex, tag[k] == quote { k += 1 }
        return (value, k)
    }

    static func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }

    static func anchor(_ id: String) -> [UInt8] { ascii("<a id=\"\(id)\"></a>") }

    // MARK: - Mobipocket 6

    static let fileposName = ascii("filepos")
    static let imageNames = [ascii("recindex"), ascii("hirecindex"), ascii("lorecindex")]

    static func kf7Path(_ k: Int) -> String { String(format: "part%04d.html", k) }

    /// - Parameters:
    ///   - text: the decompressed text.
    ///   - ncx: the NCX entries (their `position`s are byte offsets in `text`).
    ///   - resourcePath: the path an image record number (1-based) is read from, nil when it is no image.
    static func kf7(_ text: [UInt8], codec: MOBITextCodec, ncx: [MOBINCXEntry],
                    resourcePath: (Int) -> String?) -> MOBIContent {
        let tags = tagRanges(text)
        var targets = Set<Int>()
        for r in tags {
            let tag = text[r]
            var k = r.lowerBound
            while k < r.upperBound {
                if let found = numericAttribute(tag, name: fileposName, at: k) {
                    targets.insert(found.value)
                    k = found.end
                } else {
                    k += 1
                }
            }
        }
        for entry in ncx { if let p = entry.position { targets.insert(p) } }

        // Where each target's anchor goes: at its byte, moved before a tag it falls inside of, after a page break
        // it points at, and never inside a UTF-8 sequence.
        var insertAt: [Int: [Int]] = [:]
        let tagStarts = Dictionary(tags.map { ($0.lowerBound, $0) }, uniquingKeysWith: { a, _ in a })
        for t in targets {
            var p = min(max(t, 0), text.count)
            if let inside = tag(containing: p, in: tags) { p = inside.lowerBound }
            while let r = tagStarts[p], isPageBreak(text[r]) { p = r.upperBound }
            if codec == .utf8 { while p > 0, p < text.count, text[p] & 0xC0 == 0x80 { p -= 1 } }
            insertAt[p, default: []].append(t)
        }

        var parts: [[UInt8]] = [[]]
        var anchorPart: [Int: Int] = [:]
        var tagIndex = 0
        var i = 0
        while i <= text.count {
            if let here = insertAt[i] {
                for t in here.sorted() {
                    parts[parts.count - 1] += anchor("filepos\(t)")
                    anchorPart[t] = parts.count - 1
                }
            }
            guard i < text.count else { break }
            if tagIndex < tags.count, tags[tagIndex].lowerBound == i {
                let r = tags[tagIndex]
                tagIndex += 1
                if isPageBreak(text[r]) {
                    if parts[parts.count - 1].contains(where: { !isSpace($0) }) { parts.append([]) }
                } else {
                    parts[parts.count - 1] += rewriteKF7Tag(text[r], resourcePath: resourcePath)
                }
                i = r.upperBound
            } else {
                parts[parts.count - 1].append(text[i])
                i += 1
            }
        }

        // Links name the document their target ended up in.
        let marker = ascii("href=\"#filepos")
        let documents = parts.enumerated().map { (k, part) -> MOBIContent.Document in
            var out: [UInt8] = []
            out.reserveCapacity(part.count + 64)
            var j = 0
            while j < part.count {
                if part[j] == 0x68, matches(part[...], marker, at: j) {
                    var e = j + marker.count
                    var value = 0
                    while e < part.count, part[e] >= 0x30, part[e] <= 0x39 { value = value * 10 + Int(part[e] - 0x30); e += 1 }
                    let target = anchorPart[value].map(kf7Path) ?? ""
                    out += ascii("href=\"\(target)#filepos\(value)")
                    j = e
                } else {
                    out.append(part[j])
                    j += 1
                }
            }
            return MOBIContent.Document(path: kf7Path(k), html: codec.decode(out))
        }

        let toc = ncx.compactMap { entry -> MOBIContent.TOCEntry? in
            guard let p = entry.position, let part = anchorPart[p] else { return nil }
            return MOBIContent.TOCEntry(label: entry.label, depth: entry.level, path: kf7Path(part), fragment: "filepos\(p)")
        }
        return MOBIContent(documents: documents, toc: toc)
    }

    /// A tag with `filepos` turned into `href="#fileposN"` and `recindex` into `src`.
    static func rewriteKF7Tag(_ tag: ArraySlice<UInt8>, resourcePath: (Int) -> String?) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(tag.count + 16)
        var k = tag.startIndex
        scan: while k < tag.endIndex {
            if let found = numericAttribute(tag, name: fileposName, at: k) {
                out += ascii("href=\"#filepos\(found.value)\"")
                k = found.end
                continue
            }
            for name in imageNames {
                if let found = numericAttribute(tag, name: name, at: k) {
                    if let path = resourcePath(found.value) { out += ascii("src=\"\(path)\"") }
                    k = found.end
                    continue scan
                }
            }
            out.append(tag[k])
            k += 1
        }
        return out
    }

    // MARK: - KF8

    static func kf8Path(_ k: Int) -> String { String(format: "part%04d.xhtml", k) }

    /// The XHTML parts of a KF8 text. Throws `damagedFile` when the skeleton or fragment tables do not fit the text.
    static func kf8(_ text: [UInt8], header: MOBIHeader, pdb: PalmDatabase, ncx: [MOBINCXEntry],
                    resourcePath: (Int) -> String?) throws -> MOBIContent {
        var flow = text[...]
        if header.fdstCount > 1, let index = header.absolute(header.fdst, in: pdb) {
            let fdst = Array(pdb.record(index))
            if Bytes.has(fdst, "FDST", at: 0), let start = Bytes.u32(fdst, 12).map(Int.init),
               let end = Bytes.u32(fdst, 16).map(Int.init), start <= end, end <= text.count {
                flow = text[start..<end]
            }
        }
        let flow0 = Array(flow)
        guard let skeletonIndex = header.absolute(header.skeletonIndex, in: pdb) else { throw BookImportError.damagedFile }
        let skeletons = try MOBIIndex(pdb, at: skeletonIndex, codec: .utf8)
        var fragments: [(insert: Int, length: Int)] = []
        if let fragmentIndex = header.absolute(header.fragmentIndex, in: pdb) {
            for e in try MOBIIndex(pdb, at: fragmentIndex, codec: .utf8).entries {
                guard let insert = Int(String(decoding: e.ident, as: UTF8.self)), let length = e.value(6, 1),
                      insert >= 0, length >= 0 else { throw BookImportError.damagedFile }
                fragments.append((insert, length))
            }
        }

        var parts: [[UInt8]] = []
        var ranges: [Range<Int>] = []
        var next = 0
        for e in skeletons.entries {
            guard let count = e.value(1), let start = e.value(6, 0), let length = e.value(6, 1),
                  start >= 0, length >= 0, start + length <= flow0.count else { throw BookImportError.damagedFile }
            var part = Array(flow0[start..<start + length])
            var base = start + length
            for _ in 0..<count {
                guard next < fragments.count else { throw BookImportError.damagedFile }
                let f = fragments[next]
                next += 1
                guard base + f.length <= flow0.count else { throw BookImportError.damagedFile }
                var at = f.insert - start
                if at < 0 || at > part.count {
                    at = part.count
                } else if let inside = tag(containing: at, in: tagRanges(part)) {
                    at = inside.upperBound  // a damaged insert position: after the tag it falls in
                }
                part.insert(contentsOf: flow0[base..<base + f.length], at: at)
                base += f.length
            }
            parts.append(part)
            ranges.append(start..<base)
        }
        guard !parts.isEmpty else { throw BookImportError.noText }

        func locate(fid: Int, offset: Int) -> Int? {
            guard fid >= 0, fid < fragments.count else { return nil }
            return fragments[fid].insert + offset
        }
        func partOf(_ pos: Int) -> Int? {
            if let k = ranges.firstIndex(where: { $0.contains(pos) }) { return k }
            return nil
        }

        // Every position something points at gets an anchor.
        var positions = Set<Int>()
        let posPrefix = ascii("kindle:pos:fid:")
        for part in parts {
            var j = 0
            while j < part.count {
                if part[j] == 0x6B, matches(part[...], posPrefix, at: j), let ref = parsePosition(part, at: j) {
                    if let pos = locate(fid: ref.fid, offset: ref.offset) { positions.insert(pos) }
                    j = ref.end
                } else {
                    j += 1
                }
            }
        }
        for entry in ncx { if let f = entry.fragment, let pos = locate(fid: f.fid, offset: f.offset) { positions.insert(pos) } }

        var anchored: [Int: Int] = [:]  // position -> part
        var inserts: [Int: [(offset: Int, pos: Int)]] = [:]
        for pos in positions {
            guard let k = partOf(pos) else { continue }
            let tags = tagRanges(parts[k])
            var offset = min(pos - ranges[k].lowerBound, parts[k].count)
            if let inside = tag(containing: offset, in: tags) { offset = inside.upperBound }
            inserts[k, default: []].append((offset, pos))
            anchored[pos] = k
        }
        for (k, list) in inserts {
            for item in list.sorted(by: { ($0.offset, $0.pos) > ($1.offset, $1.pos) }) {
                parts[k].insert(contentsOf: anchor("kpos\(item.pos)"), at: item.offset)
            }
        }

        let embedPrefix = ascii("kindle:embed:")
        let documents = parts.enumerated().map { (k, part) -> MOBIContent.Document in
            var out: [UInt8] = []
            out.reserveCapacity(part.count)
            var j = 0
            while j < part.count {
                if part[j] == 0x6B, matches(part[...], posPrefix, at: j), let ref = parsePosition(part, at: j) {
                    if let pos = locate(fid: ref.fid, offset: ref.offset), let target = anchored[pos] {
                        out += ascii("\(kf8Path(target))#kpos\(pos)")
                    }
                    j = ref.end
                } else if part[j] == 0x6B, matches(part[...], embedPrefix, at: j) {
                    var e = j + embedPrefix.count
                    let digitsStart = e
                    while e < part.count, isBase32(part[e]) { e += 1 }
                    let number = MOBIIndex.base32(part[digitsStart..<e])
                    // `?mime=image/jpeg` and the like.
                    while e < part.count, ![0x22, 0x27, 0x29, 0x3E].contains(part[e]), !isSpace(part[e]) { e += 1 }
                    if let number, let path = resourcePath(number) { out += ascii(path) }
                    j = e
                } else {
                    out.append(part[j])
                    j += 1
                }
            }
            return MOBIContent.Document(path: kf8Path(k), html: String(decoding: out, as: UTF8.self))
        }

        let toc = ncx.compactMap { entry -> MOBIContent.TOCEntry? in
            guard let f = entry.fragment, let pos = locate(fid: f.fid, offset: f.offset), let k = anchored[pos] else {
                return nil
            }
            return MOBIContent.TOCEntry(label: entry.label, depth: entry.level, path: kf8Path(k), fragment: "kpos\(pos)")
        }
        return MOBIContent(documents: documents, toc: toc)
    }

    static func isBase32(_ c: UInt8) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x56) || (c >= 0x61 && c <= 0x76)
    }

    /// `kindle:pos:fid:XXXX:off:YYYYYYYYYY` at `at`.
    static func parsePosition(_ b: [UInt8], at: Int) -> (fid: Int, offset: Int, end: Int)? {
        var e = at + "kindle:pos:fid:".utf8.count
        let fidStart = e
        while e < b.count, isBase32(b[e]) { e += 1 }
        guard let fid = MOBIIndex.base32(b[fidStart..<e]), matches(b[...], ascii(":off:"), at: e) else { return nil }
        e += 5
        let offStart = e
        while e < b.count, isBase32(b[e]) { e += 1 }
        guard let offset = MOBIIndex.base32(b[offStart..<e]) else { return nil }
        return (fid, offset, e)
    }
}
