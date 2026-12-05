import Foundation
import ReaderCore

/// Carries highlight changes between the reader and WatchConnectivity (#165, docs/WATCH_CONNECTIVITY.md,
/// "Highlights"): a change made in the reader goes out through `send` (set by `AppEnvironment.start`, which owns the
/// connection; nothing in UI tests and previews), and a copy from the iPhone, once merged into the store, is
/// announced with `didMerge` (object: the document hash) so an open reader shows it.
@MainActor
final class HighlightRelay {
    static let shared = HighlightRelay()
    static let didMerge = Notification.Name("FolitoHighlightsDidMerge")

    /// Sends a book's highlights (tombstones included) to the iPhone.
    var send: ((String, HighlightList) -> Void)?

    func localChange(documentHash: String, list: HighlightList) {
        send?(documentHash, list)
    }

    /// The iPhone's copy of a book's highlights was merged into the store.
    nonisolated static func postMerged(documentHash: String) {
        NotificationCenter.default.post(name: didMerge, object: documentHash)
    }
}
