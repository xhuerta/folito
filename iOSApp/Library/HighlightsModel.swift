import Foundation
import ReaderCore

/// The highlights made on the watch (#165), mirrored on the iPhone per book (docs/WATCH_CONNECTIVITY.md,
/// "Highlights"). The watch sends a book's whole list (tombstones included) after every change; it is merged here
/// by timestamp (`HighlightList.merge`). A deletion here is a tombstone, sent back to the watch the same way.
/// Stored in `UserDefaults` (`HighlightStore`), like the watch; the Readest sync of highlights comes later (#70).
@MainActor
final class HighlightsModel: ObservableObject {
    /// Every book's highlights, tombstones included, by document hash.
    @Published private(set) var lists: [String: HighlightList]
    private let store: HighlightStore
    /// A book's list changed here (a deletion): send it to the watch.
    var onLocalChange: ((String, HighlightList) -> Void)?

    init(store: HighlightStore = HighlightStore()) {
        self.store = store
        lists = store.all()
    }

    /// The book's visible highlights, newest first.
    func highlights(for documentHash: String) -> [Highlight] {
        lists[documentHash]?.items ?? []
    }

    /// The watch's copy of a book's highlights. Returns whether anything changed here.
    @discardableResult
    func merge(_ list: HighlightList, documentHash: String) -> Bool {
        guard let merged = store.merge(list, documentHash: documentHash) else { return false }
        lists[documentHash] = merged
        return true
    }

    /// Deletes one highlight (a tombstone, so the watch deletes it too).
    func delete(id: UUID, documentHash: String, at date: Date = Date()) {
        let list = store.remove(id: id, documentHash: documentHash, at: date)
        guard list != lists[documentHash] else { return }
        lists[documentHash] = list
        onLocalChange?(documentHash, list)
    }

    /// The book was deleted from the iPhone library: its highlights go with it.
    func removeBook(documentHash: String) {
        store.remove(documentHash: documentHash)
        lists[documentHash] = nil
    }
}
