import Foundation
import Crypto

/// The Readest note ids of Folito's own bookmarks and highlights, and the Folito ids of notes made elsewhere.
///
/// A bookmark or highlight made in Folito goes up as `folito-<uuid>` (lowercase); a highlight split at spine items
/// (`HighlightRange.splitBySpineItem`) as `folito-<uuid>`, `folito-<uuid>-1`, `folito-<uuid>-2`… So the Folito id
/// of such a note is always read back from its id, whatever happened to the watch's storage. A note made in
/// Readest or KOReader keeps its id on the server; in Folito it gets a UUID derived from that id (`localID`), and
/// `ReadestNoteIDs` remembers the pair so a deletion in Folito reaches the right note.
public enum ReadestNoteID {
    public static let prefix = "folito-"

    /// The id of piece `piece` (0-based) of Folito's bookmark or highlight `id`.
    public static func own(_ id: UUID, piece: Int = 0) -> String {
        let base = prefix + id.uuidString.lowercased()
        return piece == 0 ? base : base + "-\(piece)"
    }

    /// The Folito id and piece of an id made by `own`; nil for any other id.
    public static func parse(_ noteID: String) -> (id: UUID, piece: Int)? {
        guard noteID.hasPrefix(prefix) else { return nil }
        let rest = noteID.dropFirst(prefix.count)
        guard rest.count >= 36, let id = UUID(uuidString: String(rest.prefix(36))) else { return nil }
        let tail = rest.dropFirst(36)
        if tail.isEmpty { return (id, 0) }
        guard tail.first == "-", let piece = Int(tail.dropFirst()), piece > 0 else { return nil }
        return (id, piece)
    }

    /// The Folito id of a note made elsewhere: a name-based UUID (md5 of the note id, version 3 bits), the same on
    /// every sync, so pulling the note again never makes a second copy.
    public static func localID(forRemote noteID: String) -> UUID {
        var bytes = Array(Insecure.MD5.hash(data: Data(("readest-note:" + noteID).utf8)))
        bytes[6] = (bytes[6] & 0x0F) | 0x30
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// For one book: the Readest note ids of the Folito bookmarks and highlights whose notes were made elsewhere (or
/// matched an existing Folito one), keyed by the Folito id. Folito's own notes need no entry (`ReadestNoteID`).
public struct ReadestNoteIDs: Codable, Sendable, Equatable {
    public private(set) var byLocalID: [String: [String]]

    public init(_ byLocalID: [UUID: [String]] = [:]) {
        self.byLocalID = Dictionary(uniqueKeysWithValues: byLocalID.map { ($0.key.uuidString, $0.value) })
    }

    public var isEmpty: Bool { byLocalID.isEmpty }

    public func noteIDs(for id: UUID) -> [String]? { byLocalID[id.uuidString] }

    /// The Folito id a note id was paired with.
    public func localID(for noteID: String) -> UUID? {
        byLocalID.first { $0.value.contains(noteID) }.flatMap { UUID(uuidString: $0.key) }
    }

    public mutating func add(_ noteID: String, for id: UUID) {
        var ids = byLocalID[id.uuidString] ?? []
        if !ids.contains(noteID) { ids.append(noteID) }
        byLocalID[id.uuidString] = ids
    }
}

/// `ReadestNoteIDs` per book (document hash) in `UserDefaults`, next to the bookmarks and highlights on the watch.
public final class ReadestNoteIDStore: @unchecked Sendable {
    public static let key = "readest.noteIDs"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func all() -> [String: ReadestNoteIDs] {
        guard let data = defaults.data(forKey: Self.key),
              let map = try? JSONDecoder().decode([String: ReadestNoteIDs].self, from: data) else { return [:] }
        return map
    }

    public func load(documentHash: String) -> ReadestNoteIDs { all()[documentHash] ?? ReadestNoteIDs() }

    public func save(_ ids: ReadestNoteIDs, documentHash: String) {
        var map = all()
        map[documentHash] = ids.isEmpty ? nil : ids
        write(map)
    }

    /// The book was deleted.
    public func remove(documentHash: String) {
        var map = all()
        guard map.removeValue(forKey: documentHash) != nil else { return }
        write(map)
    }

    public func removeAll() { defaults.removeObject(forKey: Self.key) }

    private func write(_ map: [String: ReadestNoteIDs]) {
        if map.isEmpty { defaults.removeObject(forKey: Self.key); return }
        if let data = try? JSONEncoder().encode(map) { defaults.set(data, forKey: Self.key) }
    }
}

/// Merges a book's Folito bookmarks and highlights with its Readest notes (#70). Pure, unit-tested; the watch's
/// `SyncCoordinator` fetches the notes, saves what this returns and pushes `push`.
///
/// Per Folito id, the newer side wins, compared in whole milliseconds (Readest's precision): a note's change is
/// its update or its deletion, whichever is later; on a tie a deletion wins (the server's own rule,
/// `dedupeLatest` / `outranksCopy`). A highlight split into several notes is deleted when any of them is.
/// - Readest wins: the Folito copy takes the deletion, or the note's passage and time (a note made elsewhere that
///   Folito does not have yet is added when its place can be found in this book).
/// - Folito wins: its state is pushed (a deletion as a tombstone of each live note, keeping the note's other
///   fields so nothing else is cleared on the server).
/// - Neither has the other: a live Folito item is pushed as new notes; a Folito tombstone that never reached
///   Readest is not sent.
///
/// Notes are placed in the book by their KOReader XPointers (exact: Folito's positions are crengine XPointers)
/// and, without them, by their EPUB CFI (`HighlightCFI`, approximate). Pushed notes carry XPointers and no CFI:
/// the Readest apps make their CFI from the XPointers with the real document (`convertXPointersOnPull` in
/// `useNotesSync.ts`), as they do for the KOReader plugin's notes, which is more exact than Folito's CFI.
public enum ReadestNotesSync {
    /// Style and color of the highlights Folito pushes (Readest's defaults for a new highlight).
    public static let highlightStyle = "highlight"
    public static let highlightColor = "yellow"

    public struct Result: Equatable, Sendable {
        public var highlights: HighlightList
        public var bookmarks: BookmarkList
        public var ids: ReadestNoteIDs
        /// The notes to send (distinct ids).
        public var push: [ReadestNote]
        public var highlightsChanged: Bool
        public var bookmarksChanged: Bool
    }

    /// - Parameters:
    ///   - remote: the book's notes as the server returned them, tombstones included. Types other than bookmarks
    ///     and highlights (`excerpt`, `notebook`, `ink`) are ignored.
    ///   - chapterTitle: the title shown for a position (the reader's TOC); the chapter's own title by default.
    public static func reconcile(book: ProcessedBook, identity: BookIdentity, highlights: HighlightList,
                                 bookmarks: BookmarkList, ids: ReadestNoteIDs, remote: [ReadestNote],
                                 chapterTitle: ((BookPosition) -> String?)? = nil) -> Result {
        let title = chapterTitle ?? { p in
            book.chapters.indices.contains(p.chapterIndex) ? book.chapters[p.chapterIndex].title : nil
        }
        var state = State(book: book, identity: identity, highlights: highlights, bookmarks: bookmarks, ids: ids,
                          title: title)
        let notes = latestPerID(remote.filter { ($0.type == ReadestNote.Kind.annotation || $0.type == ReadestNote.Kind.bookmark) && !$0.id.isEmpty })
        state.reconcileHighlights(notes.filter { $0.type == ReadestNote.Kind.annotation })
        state.reconcileBookmarks(notes.filter { $0.type == ReadestNote.Kind.bookmark })
        var seen = Set<String>()
        let push = state.push.filter { seen.insert($0.id).inserted }
        return Result(highlights: state.highlights, bookmarks: state.bookmarks, ids: state.ids, push: push,
                      highlightsChanged: state.highlights != highlights, bookmarksChanged: state.bookmarks != bookmarks)
    }

    /// Milliseconds since 1970, Readest's precision.
    static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    /// One note per id: the one changed last, a tombstone on a tie (the server's `dedupeLatest`).
    static func latestPerID(_ notes: [ReadestNote]) -> [ReadestNote] {
        var best: [String: ReadestNote] = [:]
        var order: [String] = []
        for n in notes {
            guard let kept = best[n.id] else { best[n.id] = n; order.append(n.id); continue }
            let a = ms(n.changedAt), b = ms(kept.changedAt)
            if a > b || (a == b && n.isDeleted && !kept.isDeleted) { best[n.id] = n }
        }
        return order.compactMap { best[$0] }
    }

    /// Which side's copy stands, by the rule above.
    enum Winner { case remote, local, neither }

    static func winner(localAt: Date, localDeleted: Bool, remoteAt: Date, remoteDeleted: Bool) -> Winner {
        let l = ms(localAt), r = ms(remoteAt)
        if r > l { return .remote }
        if l > r { return .local }
        if remoteDeleted != localDeleted { return remoteDeleted ? .remote : .local }
        return .neither
    }

    // MARK: Placing notes in the book

    /// A position from an XPointer that resolves exactly (no trimmed steps).
    static func position(xpointer: String?, in book: ProcessedBook) -> BookPosition? {
        guard let xpointer, !xpointer.isEmpty,
              case .position(let found, let trimmed)? = XPointerResolver().resolve(xpointer, percentage: nil, in: book),
              trimmed == 0 else { return nil }
        return found
    }

    /// Where a highlight note is in `book`: its XPointers, else its CFI range.
    static func range(of note: ReadestNote, in book: ProcessedBook) -> HighlightRange? {
        if let a = position(xpointer: note.xpointer0, in: book), let b = position(xpointer: note.xpointer1, in: book) {
            let r = HighlightRange(a, b)
            if !r.isEmpty { return r }
        }
        if let cfi = note.cfi { return HighlightCFI.range(fromCFI: cfi, in: book) }
        return nil
    }

    /// Where a bookmark note is in `book`: its XPointer, else the start of its CFI (a range or a point).
    static func position(of note: ReadestNote, in book: ProcessedBook) -> BookPosition? {
        if let p = position(xpointer: note.xpointer0, in: book) { return p }
        guard let cfi = note.cfi else { return nil }
        if let r = HighlightCFI.range(fromCFI: cfi, in: book) { return r.start }
        var s = cfi.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("epubcfi("), s.hasSuffix(")") { s = String(s.dropFirst("epubcfi(".count).dropLast()) }
        guard let plain = EPUBCFI.removingAssertions(s) else { return nil }
        let parts = plain.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3 { return HighlightCFI.position(parts[0] + parts[1], in: book) }
        return parts.count == 1 ? HighlightCFI.position(plain, in: book) : nil
    }

    // MARK: State

    struct State {
        let book: ProcessedBook
        let identity: BookIdentity
        var highlights: HighlightList
        var bookmarks: BookmarkList
        var ids: ReadestNoteIDs
        let title: (BookPosition) -> String?
        var push: [ReadestNote] = []

        // MARK: Highlights

        mutating func reconcileHighlights(_ notes: [ReadestNote]) {
            var groups: [UUID: [ReadestNote]] = [:]
            var order: [UUID] = []
            func put(_ n: ReadestNote, _ id: UUID) {
                if groups[id] == nil { order.append(id) }
                groups[id, default: []].append(n)
            }
            var claimed = Set<UUID>()
            for n in notes {
                if let own = ReadestNoteID.parse(n.id) { put(n, own.id); claimed.insert(own.id); continue }
                if let known = ids.localID(for: n.id) { put(n, known); claimed.insert(known); continue }
                // New to Folito. A deleted one is of no use; a live one may be a passage Folito has already.
                guard !n.isDeleted else { continue }
                let derived = ReadestNoteID.localID(forRemote: n.id)
                if highlights.highlight(id: derived) == nil, let r = ReadestNotesSync.range(of: n, in: book),
                   let same = highlights.items.first(where: { !claimed.contains($0.id) && $0.resolvedRange(in: book) == r }) {
                    ids.add(n.id, for: same.id)
                    claimed.insert(same.id)
                    put(n, same.id)
                } else {
                    put(n, derived)
                }
            }
            for id in order { reconcileHighlight(id, notes: groups[id] ?? []) }
            // Folito highlights Readest does not have at all.
            for h in highlights.all where groups[h.id] == nil && !h.isDeleted {
                push += self.notes(for: h, existing: [])
            }
        }

        mutating func reconcileHighlight(_ id: UUID, notes: [ReadestNote]) {
            let remoteAt = notes.map(\.changedAt).max() ?? .distantPast
            let remoteDeleted = notes.contains(where: \.isDeleted)
            let live = notes.filter { !$0.isDeleted }
            guard let local = highlights.highlight(id: id) else {
                // Made elsewhere: added where it can be placed.
                guard !remoteDeleted, let h = makeHighlight(id, from: live, updatedAt: remoteAt) else { return }
                if ReadestNoteID.parse(live[0].id) == nil { for n in live { ids.add(n.id, for: id) } }
                highlights.replace(h)
                return
            }
            switch ReadestNotesSync.winner(localAt: local.updatedAt, localDeleted: local.isDeleted,
                                           remoteAt: remoteAt, remoteDeleted: remoteDeleted) {
            case .neither:
                return
            case .remote:
                var h = local
                if remoteDeleted {
                    h.isDeleted = true
                } else if live.count == 1, let moved = makeHighlight(id, from: live, updatedAt: remoteAt),
                          moved.range != local.resolvedRange(in: book) || local.isDeleted {
                    // A note moved (or brought back) in Readest: its passage, Folito's creation time.
                    h = moved
                    h.createdAt = local.createdAt
                } else if local.isDeleted {
                    // Brought back, but its place cannot be found: stays deleted until Folito can show it.
                    return
                }
                h.updatedAt = remoteAt
                highlights.replace(h)
            case .local:
                push += self.notes(for: local, existing: notes)
            }
        }

        /// The highlight `live` notes stand for: the passage from the first start to the last end.
        func makeHighlight(_ id: UUID, from live: [ReadestNote], updatedAt: Date) -> Highlight? {
            let ranges = live.compactMap { ReadestNotesSync.range(of: $0, in: book) }
            guard !live.isEmpty, ranges.count == live.count,
                  let start = ranges.map(\.start).min(by: <), let end = ranges.map(\.end).max(by: <) else { return nil }
            let created = live.compactMap(\.createdAt).min() ?? updatedAt
            guard var h = Highlight.make(from: start, to: end, in: book, chapterTitle: title(start),
                                         createdAt: min(created, updatedAt), id: id) else { return nil }
            h.updatedAt = max(updatedAt, h.createdAt)
            return h
        }

        /// What to send for Folito's copy `h`: a tombstone of each live note when it is deleted, else its notes
        /// (one per spine item for Folito's own highlights).
        func notes(for h: Highlight, existing: [ReadestNote]) -> [ReadestNote] {
            if h.isDeleted {
                return existing.filter { !$0.isDeleted }.map { tombstone($0, at: h.updatedAt) }
            }
            if let mapped = ids.noteIDs(for: h.id), let noteID = mapped.first,
               let range = h.resolvedRange(in: book), range.splitBySpineItem(in: book).count == 1 {
                let base = existing.first { $0.id == noteID }
                return [note(noteID, range: range, of: h, base: base)].compactMap { $0 }
            }
            guard let range = h.resolvedRange(in: book) else { return [] }
            return range.splitBySpineItem(in: book).enumerated().compactMap { i, piece in
                let noteID = ReadestNoteID.own(h.id, piece: i)
                return note(noteID, range: piece, of: h, base: existing.first { $0.id == noteID })
            }
        }

        /// A live highlight note for `range` of `h`; `base` (the server's copy) keeps its other fields.
        func note(_ noteID: String, range: HighlightRange, of h: Highlight, base: ReadestNote?) -> ReadestNote? {
            let resolver = XPointerResolver()
            guard let a = resolver.locate(range.start, in: book), let b = resolver.locate(range.end, in: book) else { return nil }
            var n = base ?? ReadestNote(id: noteID, type: ReadestNote.Kind.annotation, bookHash: identity.partialMD5,
                                        style: ReadestNotesSync.highlightStyle, color: ReadestNotesSync.highlightColor,
                                        note: "")
            n.bookHash = identity.partialMD5
            n.metaHash = identity.metaHash
            if base == nil || base?.xpointer0 != a.xpointer || base?.xpointer1 != b.xpointer {
                // The passage changed: the old CFI no longer fits; Readest makes a new one from the XPointers.
                n.cfi = nil
            }
            n.xpointer0 = a.xpointer
            n.xpointer1 = b.xpointer
            n.text = Highlight.text(of: range, in: book)
            n.createdAt = h.createdAt
            n.updatedAt = h.updatedAt
            n.deletedAt = nil
            return n
        }

        // MARK: Bookmarks

        mutating func reconcileBookmarks(_ notes: [ReadestNote]) {
            var groups: [UUID: ReadestNote] = [:]
            var order: [UUID] = []
            var claimed = Set<UUID>()
            for n in notes {
                let id: UUID
                if let own = ReadestNoteID.parse(n.id) {
                    id = own.id
                } else if let known = ids.localID(for: n.id) {
                    id = known
                } else {
                    guard !n.isDeleted else { continue }
                    let derived = ReadestNoteID.localID(forRemote: n.id)
                    if bookmarks.bookmark(id: derived) == nil, let p = ReadestNotesSync.position(of: n, in: book),
                       let same = bookmarks.items.first(where: { !claimed.contains($0.id) && $0.resolvedPosition(in: book) == p }) {
                        ids.add(n.id, for: same.id)
                        id = same.id
                    } else {
                        id = derived
                    }
                }
                claimed.insert(id)
                if let kept = groups[id] {
                    // Two notes for one bookmark (should not happen): the later change stands.
                    if ReadestNotesSync.ms(n.changedAt) > ReadestNotesSync.ms(kept.changedAt) { groups[id] = n }
                } else {
                    groups[id] = n
                    order.append(id)
                }
            }
            for id in order { if let n = groups[id] { reconcileBookmark(id, note: n) } }
            for b in bookmarks.all where groups[b.id] == nil && !b.isDeleted {
                if let n = note(for: b, base: nil) { push.append(n) }
            }
        }

        mutating func reconcileBookmark(_ id: UUID, note n: ReadestNote) {
            guard let local = bookmarks.bookmark(id: id) else {
                guard !n.isDeleted, let b = makeBookmark(id, from: n) else { return }
                if ReadestNoteID.parse(n.id) == nil { ids.add(n.id, for: id) }
                bookmarks.replace(b)
                return
            }
            switch ReadestNotesSync.winner(localAt: local.updatedAt, localDeleted: local.isDeleted,
                                           remoteAt: n.changedAt, remoteDeleted: n.isDeleted) {
            case .neither:
                return
            case .remote:
                var b = local
                if n.isDeleted {
                    b.isDeleted = true
                } else if let moved = makeBookmark(id, from: n),
                          moved.position != local.resolvedPosition(in: book) || local.isDeleted {
                    b = moved
                    b.createdAt = local.createdAt
                } else if local.isDeleted {
                    return
                }
                b.updatedAt = n.changedAt
                bookmarks.replace(b)
            case .local:
                if local.isDeleted {
                    if !n.isDeleted { push.append(tombstone(n, at: local.updatedAt)) }
                } else if let live = note(for: local, base: n) {
                    push.append(live)
                }
            }
        }

        func makeBookmark(_ id: UUID, from n: ReadestNote) -> Bookmark? {
            guard let p = ReadestNotesSync.position(of: n, in: book) else { return nil }
            let updated = n.changedAt
            guard var b = Bookmark.make(at: p, in: book, chapterTitle: title(p),
                                        createdAt: min(n.createdAt ?? updated, updated), id: id) else { return nil }
            b.updatedAt = max(updated, b.createdAt)
            return b
        }

        /// A live bookmark note for `b`; `base` (the server's copy) keeps its other fields.
        func note(for b: Bookmark, base: ReadestNote?) -> ReadestNote? {
            guard let p = b.resolvedPosition(in: book), let located = XPointerResolver().locate(p, in: book) else { return nil }
            let noteID = base?.id ?? ids.noteIDs(for: b.id)?.first ?? ReadestNoteID.own(b.id)
            var n = base ?? ReadestNote(id: noteID, type: ReadestNote.Kind.bookmark, bookHash: identity.partialMD5, note: "")
            n.bookHash = identity.partialMD5
            n.metaHash = identity.metaHash
            if base?.xpointer0 != located.xpointer { n.cfi = nil }
            n.xpointer0 = located.xpointer
            n.xpointer1 = nil
            n.text = b.snippet
            n.createdAt = b.createdAt
            n.updatedAt = b.updatedAt
            n.deletedAt = nil
            return n
        }

        // MARK: Both

        /// The server's note marked deleted at `date`, its other fields as they are (a push writes every column
        /// it names).
        func tombstone(_ n: ReadestNote, at date: Date) -> ReadestNote {
            var t = n
            t.bookHash = identity.partialMD5
            if t.metaHash == nil { t.metaHash = identity.metaHash }
            t.deletedAt = date
            t.updatedAt = date
            return t
        }
    }
}
