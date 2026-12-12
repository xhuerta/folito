import Foundation

/// Which Drive file a book came from (#163): the file id and the `modifiedTime` it had when it was imported.
public struct DriveImportRecord: Codable, Equatable, Sendable {
    public var fileID: String
    public var name: String
    public var modifiedTime: String?
    public var size: Int64?
    /// The library book made from it (`LibraryEntry.documentHash`).
    public var documentHash: String
    public var importedAt: Date

    public init(fileID: String, name: String, modifiedTime: String?, size: Int64?, documentHash: String, importedAt: Date) {
        self.fileID = fileID
        self.name = name
        self.modifiedTime = modifiedTime
        self.size = size
        self.documentHash = documentHash
        self.importedAt = importedAt
    }
}

/// The Drive bookkeeping of the library: one record per imported Drive file. Kept on the iPhone only (app
/// settings); signing out of Google Drive deletes it, never the books.
public struct DriveImportLedger: Codable, Equatable, Sendable {
    public private(set) var records: [String: DriveImportRecord] = [:]

    public init() {}

    /// What picking (or checking) a file means for the library.
    public enum Status: Equatable, Sendable {
        /// Not imported from Drive yet, or its book was deleted from the library since.
        case new
        /// Imported, and unchanged in Drive since: the book is already in the library.
        case unchanged(documentHash: String)
        /// Imported, but the file changed in Drive since (another `modifiedTime`, or size): *Update* is offered.
        case changed(documentHash: String)
    }

    /// `libraryHashes`: the books in the library now. A record whose book is gone counts as new.
    public func status(of file: DriveFile, libraryHashes: Set<String>) -> Status {
        guard let record = records[file.id], libraryHashes.contains(record.documentHash) else { return .new }
        let timeChanged = file.modifiedTime != nil && file.modifiedTime != record.modifiedTime
        let sizeChanged = file.size != nil && record.size != nil && file.size != record.size
        return timeChanged || sizeChanged ? .changed(documentHash: record.documentHash) : .unchanged(documentHash: record.documentHash)
    }

    /// Remembers that `file` (as it is now) became the book `documentHash`. Records of other files that pointed
    /// at the same book are kept (the same book can be in Drive twice).
    public mutating func record(_ file: DriveFile, documentHash: String, at date: Date = Date()) {
        records[file.id] = DriveImportRecord(fileID: file.id, name: file.name, modifiedTime: file.modifiedTime,
                                             size: file.size, documentHash: documentHash, importedAt: date)
    }

    /// An updated file became a new book (its content changed, so its id did): records pointing at the old book
    /// follow it.
    public mutating func replaceBook(_ old: String, with new: String) {
        for key in records.keys where records[key]?.documentHash == old { records[key]?.documentHash = new }
    }

    /// Forgets records whose book is no longer in the library. Returns how many were removed.
    @discardableResult
    public mutating func prune(keeping libraryHashes: Set<String>) -> Int {
        let before = records.count
        records = records.filter { libraryHashes.contains($0.value.documentHash) }
        return before - records.count
    }

    public mutating func removeAll() { records = [:] }

    /// The records whose book is still in the library, for *Check for Updates*, sorted by name.
    public func records(inLibrary libraryHashes: Set<String>) -> [DriveImportRecord] {
        records.values.filter { libraryHashes.contains($0.documentHash) }
            .sorted { ($0.name.localizedLowercase, $0.fileID) < ($1.name.localizedLowercase, $1.fileID) }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// An empty ledger for missing or unreadable data.
    public static func decode(_ data: Data?) -> DriveImportLedger {
        guard let data else { return DriveImportLedger() }
        return (try? JSONDecoder().decode(DriveImportLedger.self, from: data)) ?? DriveImportLedger()
    }
}
