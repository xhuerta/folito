import Foundation
import ReaderCore

struct StoredPosition: Codable, Equatable {
    var position: BookPosition
    /// 0...1 of the whole book, kept for the library list.
    var percentage: Double
}

/// Per-book local reading position (keyed by documentHash), persisted in UserDefaults.
final class PositionStore: @unchecked Sendable {
    private static let prefix = "position."
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Estimated time left per book, kept next to the positions (same defaults) and removed with them.
    var readingTimes: ReadingTimeStore { ReadingTimeStore(defaults: defaults) }
    /// The reading speed learned on this watch.
    var readingSpeed: ReadingSpeedStore { ReadingSpeedStore(defaults: defaults) }
    /// The reader's bookmarks per book (#65), kept next to the positions and removed with them.
    var bookmarks: BookmarkStore { BookmarkStore(defaults: defaults) }
    /// The reader's highlights per book (#165), kept next to the positions and removed with them.
    var highlights: HighlightStore { HighlightStore(defaults: defaults) }
    /// The Readest note ids of bookmarks and highlights made elsewhere (#70), removed with the book.
    var readestNoteIDs: ReadestNoteIDStore { ReadestNoteIDStore(defaults: defaults) }

    func load(_ documentHash: String) -> StoredPosition? {
        guard let data = defaults.data(forKey: Self.prefix + documentHash) else { return nil }
        return try? JSONDecoder().decode(StoredPosition.self, from: data)
    }

    func save(_ value: StoredPosition, for documentHash: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: Self.prefix + documentHash)
    }

    func remove(_ documentHash: String) {
        defaults.removeObject(forKey: Self.prefix + documentHash)
        readingTimes.remove(documentHash: documentHash)
        bookmarks.remove(documentHash: documentHash)
        highlights.remove(documentHash: documentHash)
        readestNoteIDs.remove(documentHash: documentHash)
    }

    func removeAll() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.prefix) {
            defaults.removeObject(forKey: key)
        }
        readingTimes.removeAll()
        readingSpeed.reset()
        bookmarks.removeAll()
        highlights.removeAll()
        readestNoteIDs.removeAll()
    }
}
