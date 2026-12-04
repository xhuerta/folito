import Foundation

/// The encoding a plain-text book was decoded with (#162).
public enum TextEncoding: String, Sendable, Equatable {
    case utf8
    case utf16LittleEndian
    case utf16BigEndian
    case windows1252
    case latin1
}

/// Detects the encoding of plain text and decodes it: a byte-order mark (UTF-8, UTF-16), BOM-less UTF-16
/// recognized by its zero bytes, valid UTF-8, then Windows-1252 with Latin-1 for the five bytes 1252 leaves
/// undefined. The last step accepts any bytes, so decoding never fails; `looksLikeText` tells text from binary.
public enum TextEncodingDetector {
    public static func decode(_ data: Data) -> (text: String, encoding: TextEncoding) {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            return (String(decoding: bytes.dropFirst(3), as: UTF8.self), .utf8)
        }
        if bytes.starts(with: [0xFF, 0xFE]) { return (utf16(bytes.dropFirst(2), bigEndian: false), .utf16LittleEndian) }
        if bytes.starts(with: [0xFE, 0xFF]) { return (utf16(bytes.dropFirst(2), bigEndian: true), .utf16BigEndian) }
        if let bigEndian = bomlessUTF16(bytes) {
            return (utf16(bytes[...], bigEndian: bigEndian), bigEndian ? .utf16BigEndian : .utf16LittleEndian)
        }
        if let s = String(validatingUTF8Bytes: bytes) { return (s, .utf8) }
        return windows1252(bytes)
    }

    /// UTF-16 without a BOM: in mostly-ASCII text every other byte is zero. Returns whether it is big-endian,
    /// nil when the bytes do not look like UTF-16.
    static func bomlessUTF16(_ bytes: [UInt8]) -> Bool? {
        let sample = bytes.prefix(4096)
        guard sample.count >= 4 else { return nil }
        var zeroEven = 0, zeroOdd = 0
        for (i, b) in sample.enumerated() where b == 0 {
            if i % 2 == 0 { zeroEven += 1 } else { zeroOdd += 1 }
        }
        let half = sample.count / 2
        if zeroOdd * 10 >= half * 4, zeroEven * 20 < half { return false }  // "a\0b\0": little-endian
        if zeroEven * 10 >= half * 4, zeroOdd * 20 < half { return true }   // "\0a\0b": big-endian
        return nil
    }

    static func utf16<C: Collection>(_ bytes: C, bigEndian: Bool) -> String where C.Element == UInt8 {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var it = bytes.makeIterator()
        while let a = it.next() {
            guard let b = it.next() else { break }  // an odd trailing byte is dropped
            units.append(bigEndian ? UInt16(a) << 8 | UInt16(b) : UInt16(b) << 8 | UInt16(a))
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// Windows-1252 for 0x80–0x9F, Latin-1 elsewhere (and for the bytes 1252 leaves undefined). Reported as
    /// Latin-1 when no byte needs the 1252 table.
    static func windows1252(_ bytes: [UInt8]) -> (text: String, encoding: TextEncoding) {
        var scalars = String.UnicodeScalarView()
        var used1252 = false
        for b in bytes {
            if b >= 0x80, b <= 0x9F, let mapped = cp1252[b] {
                scalars.append(mapped)
                used1252 = true
            } else {
                scalars.append(Unicode.Scalar(b))
            }
        }
        return (String(scalars), used1252 ? .windows1252 : .latin1)
    }

    private static let cp1252: [UInt8: Unicode.Scalar] = {
        let table: [UInt8: UInt32] = [
            0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021,
            0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D,
            0x91: 0x2018, 0x92: 0x2019, 0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014,
            0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178,
        ]
        return table.compactMapValues(Unicode.Scalar.init)
    }()

    /// Whether decoded text is text rather than binary: no NUL characters and few other control characters.
    public static func looksLikeText(_ text: String) -> Bool {
        var total = 0, control = 0
        for scalar in text.unicodeScalars.prefix(65_536) {
            total += 1
            if scalar.value == 0 { return false }
            if scalar.value < 0x20, scalar != "\n", scalar != "\r", scalar != "\t", scalar != "\u{0C}", scalar != "\u{1B}" {
                control += 1
            } else if scalar.value == 0xFFFD {
                control += 1  // replacement characters: bytes that were not valid in the detected encoding
            }
        }
        return total == 0 || control * 100 <= total * 2
    }
}

extension String {
    /// Strict UTF-8 decoding: nil when the bytes are not valid UTF-8.
    init?(validatingUTF8Bytes bytes: [UInt8]) {
        var it = bytes.makeIterator()
        var decoder = UTF8()
        var scalars = String.UnicodeScalarView()
        loop: while true {
            switch decoder.decode(&it) {
            case .scalarValue(let s): scalars.append(s)
            case .emptyInput: break loop
            case .error: return nil
            }
        }
        self = String(scalars)
    }
}
