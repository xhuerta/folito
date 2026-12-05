import Foundation

/// One Readest note (a bookmark or a highlight) as `/api/sync` carries it (#70).
///
/// Field names come from Readest's open source (readest/readest at `98fc86c`): `BookNote` in
/// `apps/readest-app/src/types/book.ts` (camelCase, epoch-ms dates, what a push sends) and `DBBookNote` in
/// `src/types/records.ts` (snake_case, ISO dates, what a pull returns), converted by `transformBookNoteToDB` /
/// `transformBookNoteFromDB` in `src/utils/transform.ts`. A note is keyed by `(book_hash, id)` on the server
/// (`upsertRecords('book_notes', ['book_hash', 'id'], …)` in `src/pages/api/sync.ts`). Only the fields Folito
/// uses are kept; a push leaves the others out, and the server keeps what is stored for them.
public struct ReadestNote: Sendable, Equatable {
    /// `BookNoteType` values Folito syncs (`'bookmark' | 'annotation' | 'excerpt' | 'notebook' | 'ink'`).
    public enum Kind {
        public static let bookmark = "bookmark"
        /// A highlight (style `highlight`, `underline` or `squiggly`), with or without a note.
        public static let annotation = "annotation"
    }

    /// Readest's own ids are 7 random characters (`uniqueId()` in `src/utils/misc.ts`), the KOReader plugin's
    /// the first 7 hex digits of an md5; Folito's are `ReadestNoteID.own(...)`.
    public var id: String
    public var type: String
    public var bookHash: String
    public var metaHash: String?
    /// EPUB CFI of the note (a range for a highlight), written by the Readest apps.
    public var cfi: String?
    /// KOReader XPointers of the start and the end (`pos0` / `pos1`); `xpointer1` is nil for a bookmark.
    public var xpointer0: String?
    public var xpointer1: String?
    public var page: Int?
    public var text: String?
    /// `HighlightStyle`: `highlight`, `underline`, `squiggly`.
    public var style: String?
    /// `HighlightColor`: `red`, `yellow`, `green`, `blue`, `violet` or a CSS color.
    public var color: String?
    /// The reader's own note on a highlight ("" for none).
    public var note: String?
    public var createdAt: Date?
    public var updatedAt: Date?
    /// Set on a deleted note (the server keeps it as a tombstone).
    public var deletedAt: Date?

    public init(id: String, type: String, bookHash: String, metaHash: String? = nil, cfi: String? = nil,
                xpointer0: String? = nil, xpointer1: String? = nil, page: Int? = nil, text: String? = nil,
                style: String? = nil, color: String? = nil, note: String? = nil, createdAt: Date? = nil,
                updatedAt: Date? = nil, deletedAt: Date? = nil) {
        self.id = id
        self.type = type
        self.bookHash = bookHash
        self.metaHash = metaHash
        self.cfi = cfi
        self.xpointer0 = xpointer0
        self.xpointer1 = xpointer1
        self.page = page
        self.text = text
        self.style = style
        self.color = color
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public var isDeleted: Bool { deletedAt != nil }

    /// The note's latest change: its update or its deletion, whichever is later (the server's `latestChangeMs`:
    /// KOReader's tombstones keep the highlight's `updated_at`).
    public var changedAt: Date {
        max(updatedAt ?? createdAt ?? .distantPast, deletedAt ?? .distantPast)
    }

    /// A `book_notes` row as a pull returns it (snake_case, ISO dates); camelCase keys are accepted too. Nil
    /// without an id or a type.
    static func parse(_ row: [String: Any]) -> ReadestNote? {
        func string(_ snake: String, _ camel: String) -> String? {
            let s = (row[snake] ?? row[camel]) as? String
            return (s?.isEmpty ?? true) ? nil : s
        }
        guard let id = string("id", "id"), let type = string("type", "type") else { return nil }
        let page = (row["page"] as? NSNumber).flatMap { $0 is Bool ? nil : $0.intValue }
        return ReadestNote(id: id, type: type, bookHash: string("book_hash", "bookHash") ?? "",
                           metaHash: string("meta_hash", "metaHash"),
                           cfi: string("cfi", "cfi"),
                           xpointer0: string("xpointer0", "xpointer0"),
                           xpointer1: string("xpointer1", "xpointer1"),
                           page: page,
                           text: (row["text"] as? String),
                           style: string("style", "style"),
                           color: string("color", "color"),
                           note: row["note"] as? String,
                           createdAt: ReadestHTTP.date(row["created_at"] ?? row["createdAt"]),
                           updatedAt: ReadestHTTP.date(row["updated_at"] ?? row["updatedAt"]),
                           deletedAt: ReadestHTTP.date(row["deleted_at"] ?? row["deletedAt"]))
    }

    /// The note as a push sends it: a camelCase `BookNote`, dates in epoch ms (the KOReader plugin's
    /// `buildNoteDescriptor`). Fields that are nil are left out; `deletedAt` is always sent, the server turns a
    /// missing one into NULL.
    func pushBody() -> [String: Any] {
        func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
        var out: [String: Any] = ["id": id, "type": type, "bookHash": bookHash, "note": note ?? ""]
        if let metaHash, !metaHash.isEmpty { out["metaHash"] = metaHash }
        if let cfi { out["cfi"] = cfi }
        if let xpointer0 { out["xpointer0"] = xpointer0 }
        if let xpointer1 { out["xpointer1"] = xpointer1 }
        if let page { out["page"] = page }
        if let text { out["text"] = text }
        if let style { out["style"] = style }
        if let color { out["color"] = color }
        if let createdAt { out["createdAt"] = ms(createdAt) }
        if let updatedAt { out["updatedAt"] = ms(updatedAt) }
        out["deletedAt"] = deletedAt.map { ms($0) as Any } ?? NSNull()
        return out
    }
}
