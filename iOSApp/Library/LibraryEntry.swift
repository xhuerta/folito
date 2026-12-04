import Foundation
import ReaderCore

/// One imported book as listed in the library. Persisted as `library.json`.
struct LibraryEntry: Codable, Identifiable, Equatable, Sendable {
    var id: String { documentHash }
    var documentHash: String
    var title: String
    var author: String
    /// File name (inside the books directory) of the compressed ProcessedBook.
    var fileName: String
    /// Size in bytes of the compressed payload.
    var size: Int
    var importedAt: Date
    var sentToWatch: Bool
    /// Set when the user deleted the book on the watch: the installation id of that watch app ("" when it was
    /// not reported). Such a book is not sent automatically any more; "Send to Apple Watch" clears it, and so does
    /// a library report from another watch installation (reset, reinstall or re-pair). nil = not removed there.
    /// Optional, so libraries saved before it existed decode unchanged.
    var removedOnWatch: String? = nil
    /// Language of the bundled sample book this entry was imported from (see `SampleBooks`), nil for the
    /// user's own books. The library shows a "Sample" badge for these; otherwise they are ordinary books.
    /// Optional, so libraries saved before samples existed decode unchanged.
    var sampleLanguage: String? = nil
    /// Readest `meta_hash` of the book (sent when the book is uploaded to Readest). Optional: entries saved
    /// before the Readest library existed decode unchanged.
    var metaHash: String? = nil
    /// Whether the EPUB has a usable cover (stored by `CoverStore`); nil until the book has been checked, which
    /// happens at import, or lazily for books imported before covers existed (`LibraryStore.fillMissingCovers`).
    var hasCover: Bool? = nil
    /// Descriptive metadata read from the EPUB (description, series, publisher, …); nil when unknown.
    var details: EPUBDetails? = nil
    /// Details the user took from Open Library (docs/ONLINE_METADATA.md), kept apart from the EPUB's own so they
    /// never overwrite it and can be removed again; nil when none. When `online?.hasCover` is true, the stored
    /// cover files are Open Library's (the EPUB has no cover).
    var online: OnlineBookDetails? = nil
    /// When the background lookup (*Find Missing Details Online*) last tried this book, so it runs once per book.
    var onlineLookupAt: Date? = nil
    /// Read status ("Finished", docs/WATCH_CONNECTIVITY.md "Read status") with the time it was set; nil = never set
    /// on this iPhone. Synced with the watch and, for books in Readest, with the row's `reading_status`.
    /// Optional, so libraries saved before it existed decode unchanged.
    var readStatus: ReadStatusMark? = nil
    /// "Sync Progress for This Book" (#167) with the time it was set; nil = never changed (on). Synced with the
    /// watch, last writer wins. Optional, so libraries saved before it existed decode unchanged.
    var syncSwitch: BookSyncSwitch? = nil
    /// When the watch last reported a new reading position for the book (the Library's "Recently Read" order,
    /// #114), and the fraction it reported then (to tell a new position from a repeated report). nil = no move
    /// seen yet. Optional, so libraries saved before they existed decode unchanged.
    var lastReadAt: Date? = nil
    var lastReadFraction: Double? = nil
    /// The format the book was imported from (`BookFormat` raw value, #162); nil for books imported before other
    /// formats existed, which are all EPUB. A string, so a library written by a newer build still decodes.
    var format: String? = nil

    var isSample: Bool { sampleLanguage != nil }

    /// The format of the imported file (EPUB when unknown).
    var bookFormat: BookFormat { format.flatMap(BookFormat.init(rawValue:)) ?? .epub }

    /// Readest takes EPUB files only: books in other formats are not offered for upload.
    var canUploadToReadest: Bool { bookFormat.isEPUBContainer }

    /// Whether the book's progress may sync at all (its switch; on by default).
    var syncsProgress: Bool { syncSwitch?.isOn ?? true }

    /// Marked as finished (here, on the watch or in Readest).
    var isFinished: Bool { readStatus?.isFinished == true }

    /// The user deleted this book on the watch (see `removedOnWatch`).
    var isRemovedOnWatch: Bool { removedOnWatch != nil }

    /// Whether the book has a cover from the EPUB itself (not the placeholder, not an Open Library cover).
    var hasEPUBCover: Bool { hasCover == true && online?.hasCover != true }

    /// The values to show: the EPUB's, with Open Library's only where the EPUB has none.
    var mergedDetails: MergedBookDetails { OnlineMetadataMerge.merged(details: details, online: online) }

    /// Whether an online lookup could add a cover or a description.
    var needsOnlineLookup: Bool {
        OnlineMetadataMerge.needsLookup(details: details, hasEPUBCover: hasEPUBCover, online: online)
    }

    /// What may leave the device for a lookup: the ISBN, the title and the authors (only the first is sent).
    var lookupQuery: OnlineLookupQuery {
        OnlineLookupQuery(isbn: details?.isbn, title: title, authors: details?.authors ?? [author])
    }

    static func fileName(forHash hash: String) -> String { "\(hash).wrbook" }
    /// The original EPUB, kept next to the payload so the book can be uploaded to Readest byte for byte.
    static func originalFileName(forHash hash: String) -> String { "\(hash).epub" }

    /// The original file of a book in `format`: `<hash>.epub` for EPUB and KEPUB, `<hash>.txt` for TXT, ...
    static func originalFileName(forHash hash: String, format: BookFormat) -> String {
        "\(hash).\(format.fileExtension)"
    }
}

/// Pure helpers for presenting metadata.
enum BookDisplay {
    static func author(from authors: [String]) -> String {
        let cleaned = authors.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else {
            return String(localized: "Unknown author", comment: "Shown when an EPUB lists no author")
        }
        return cleaned.joined(separator: ", ")
    }

    static func title(_ raw: String, fallbackFileName: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        return (fallbackFileName as NSString).deletingPathExtension
    }
}
