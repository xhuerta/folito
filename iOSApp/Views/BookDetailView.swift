import SwiftUI
import UIKit
import ReaderCore

/// Navigation value of a local book's detail screen.
struct BookDetailRoute: Hashable {
    let hash: String
}

/// A local book: large cover, title, authors, series, description, publication details, reading state and the
/// same actions as the Library row. Everything shown comes from the EPUB and the watch, plus the details the user
/// took from Open Library (*Find Details Online*, docs/ONLINE_METADATA.md), each marked "From Open Library".
struct BookDetailView: View {
    let hash: String
    @ObservedObject var library: LibraryStore
    @ObservedObject var connectivity: PhoneConnectivity
    var sendToWatch: (LibraryEntry) -> Void
    @EnvironmentObject private var onlineMetadata: OnlineMetadataModel
    @EnvironmentObject private var dictionaries: DictionaryManager
    /// The passages highlighted on the watch (#165).
    @EnvironmentObject private var highlights: HighlightsModel
    @State private var showOnlineLookup = false
    @Environment(ReadestLibraryModel.self) private var readest: ReadestLibraryModel?
    @Environment(\.dismiss) private var dismiss
    /// The active sync service (nil = sync off): the Sync card is shown only while one is set up (#167).
    @Environment(\.activeSyncConnectorID) private var activeSyncConnectorID
    @State private var deletion = BookDeletion()
    @State private var showFullDescription = false
    /// The collection picker (#164).
    @State private var showCollectionPicker = false

    /// Longer descriptions are shortened (at a word, with "…") behind a "More" button. The text is cut, not
    /// line-limited, so nothing on screen is clipped at any text size.
    static let descriptionPreviewLength = 280

    private var entry: LibraryEntry? { library.entries.first { $0.documentHash == hash } }

    var body: some View {
        Group {
            if let entry {
                content(entry)
            } else {
                ContentUnavailableView("Book Removed", systemImage: "book.closed")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .modifier(BookDeletionDialogs(library: library, readest: readest, deletion: $deletion))
        .sheet(isPresented: $showOnlineLookup) {
            OnlineMatchSheet(hash: hash, library: library, provider: onlineMetadata.provider)
        }
        .sheet(isPresented: $showCollectionPicker) {
            CollectionPicker(target: CollectionTarget(hashes: [hash], title: entry?.title ?? ""), library: library)
        }
        .onChange(of: entry == nil) { _, removed in
            if removed { dismiss() }
        }
    }

    /// A scroll view of cards, not a `List`: as a `List` at the largest text size the accessibility audit
    /// reported Dynamic Type and Text clipped findings with no element on the pages showing the section
    /// headers, the `LabeledContent` rows (which switch to a stacked layout at accessibility sizes) and the
    /// action rows, and "partially unsupported" on the More row (docs/ACCESSIBILITY.md). Here every row has
    /// one layout at every text size and every text uses a text style.
    private func content(_ entry: LibraryEntry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header(entry)
                if let text = entry.mergedDetails.description {
                    section(Text("Description", comment: "Book detail section: the book's own blurb")) {
                        description(text.value)
                        if text.source == .openLibrary { Self.fromOpenLibrary }
                    }
                }
                section(Text("Information", comment: "Book detail section: publisher, year, language, progress")) {
                    information(entry)
                }
                section(Text("Collections", comment: "Book detail section: the user collections the book is in")) {
                    collections(entry)
                }
                section(Text("Highlights", comment: "Book detail section: the passages highlighted on the Apple Watch")) {
                    BookHighlightsSection(documentHash: entry.documentHash, highlights: highlights)
                }
                section(nil) { actions(entry) }
                // Last, below the actions: the per-book sync switch (#167), only while a sync service is set up and
                // the switch can do something: not for a book known to be outside the Readest library, which could
                // not sync either way (the actions explain that under Upload to Readest instead).
                if BookDetailSyncRules.showsSyncSection(hash: entry.documentHash,
                                                        activeConnectorID: activeSyncConnectorID,
                                                        readestLinked: readestLinkedHashes) {
                    section(Text("Sync", comment: "Book detail section: the per-book sync switch")) {
                        bookSync(entry)
                    }
                }
                if let online = entry.online {
                    OpenLibraryCredit(pageURL: online.sourceURL)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(entry.title)
        // The bar shows the title on one line, cut with "…" when long ("Alice’s Adventures in Wonderland"), which
        // the Text clipped audit flags. The header below has the whole title (wrapping, a VoiceOver header), so
        // the bar's copy is hidden from VoiceOver; `navigationTitle` still names the bar and the back button.
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(entry.title)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("bookDetail")
    }

    /// A titled card, like an inset grouped list section.
    private func section<Content: View>(_ title: Text?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                title
                    .font(.headline)
                    .foregroundStyle(.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    // MARK: Header

    private func header(_ entry: LibraryEntry) -> some View {
        VStack(spacing: 12) {
            CoverThumbnail(image: entry.hasCover == true ? CoverImages.shared.cover(hash: entry.documentHash,
                                                                                    in: library.booksDirectory) : nil,
                           title: entry.title, author: entry.author, width: 150)
                .padding(.bottom, 4)
            if entry.online?.hasCover == true {
                Text("Cover from Open Library", comment: "Book detail: caption under a cover found online")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .accessibilityIdentifier("onlineCoverCaption")
            }
            Text(entry.title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(entry.author)
                .font(.body)
                .foregroundStyle(.secondaryText)
                .multilineTextAlignment(.center)
            if let series = entry.details?.series {
                Text(Self.seriesText(series))
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
                    .multilineTextAlignment(.center)
            }
            if readStatusMark(entry)?.isFinished == true {
                FinishedBadge()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    /// "Book 2 of Dune", or "Part of Dune" without a position.
    static func seriesText(_ series: BookSeries) -> String {
        guard let index = series.index else {
            return String(localized: "Part of \(series.name)", comment: "Book detail: series without a position; the placeholder is the series name")
        }
        let number = index.formatted(.number.precision(.fractionLength(0...2)))
        return String(localized: "Book \(number) of \(series.name)",
                      comment: "Book detail: position in a series, e.g. “Book 2 of Dune”; placeholders: number, series name")
    }

    // MARK: Description

    @ViewBuilder
    private func description(_ text: String) -> some View {
        let preview = DescriptionExcerpt.excerpt(text, maxCharacters: Self.descriptionPreviewLength)
        Text(verbatim: showFullDescription || !preview.truncated ? text : preview.text)
            .font(.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("bookDescription")
        if preview.truncated {
            // A text-style font, no line limit: the label grows with Dynamic Type; the minimum height keeps a
            // 44 pt hit area at small sizes.
            Button {
                showFullDescription.toggle()
            } label: {
                Group {
                    if showFullDescription {
                        Text("Less", comment: "Button: collapse the book description")
                    } else {
                        Text("More", comment: "Button: show the whole book description")
                    }
                }
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityHint(showFullDescription ? Text("Shows a shorter description.")
                                                   : Text("Shows the whole description."))
            .accessibilityIdentifier("bookDescriptionMore")
        }
    }

    // MARK: Information

    @ViewBuilder
    private func information(_ entry: LibraryEntry) -> some View {
        let details = entry.details
        let merged = entry.mergedDetails
        let state = watchState(entry)
        if let publisher = merged.publisher {
            row(Text("Publisher", comment: "Book detail label"), value: publisher.value, online: publisher.source == .openLibrary)
        }
        if let year = merged.year {
            row(Text("Published", comment: "Book detail label: publication year"), value: String(year.value),
                online: year.source == .openLibrary)
        }
        if let language = details?.language {
            row(Text("Language", comment: "Book detail label"),
                value: Locale.current.localizedString(forIdentifier: language) ?? language)
        }
        BookDictionaryRow(language: details?.language, manager: dictionaries)
        if let fraction = connectivity.watchProgress[entry.documentHash] {
            row(Text("Progress", comment: "Book detail label: how much has been read on the watch"),
                value: String(localized: "\(DisplayFormat.percent(fraction)) read",
                              comment: "Book detail: reading progress on the watch; the placeholder is a percentage"))
        }
        // No "… left" on a finished book (#169).
        if state == .onWatch,
           let seconds = ReadingTimeEstimator.shownTimeLeft(connectivity.watchTimeRemaining[entry.documentHash],
                                                            isFinished: readStatusMark(entry)?.isFinished == true) {
            row(Text("Time Remaining", comment: "Book detail label: estimated reading time left"),
                value: DisplayFormat.timeLeft(seconds, style: .full))
        }
        let transfer = state == .sending ? connectivity.bookTransfers[entry.documentHash] : nil
        row(Text("Apple Watch", comment: "Book detail label: whether the book is on the watch"),
            value: transfer?.text() ?? state.text)
        if let subjects = merged.subjects {
            row(Text("Subjects", comment: "Book detail label: the book's subjects or genres"),
                value: subjects.value.joined(separator: ", "), online: subjects.source == .openLibrary)
        }
        if let isbn = details?.isbn {
            row(Text(verbatim: "ISBN"), value: isbn) // i18n-ignore: an international standard abbreviation
        }
        row(Text("File Size", comment: "Book detail label: size of the converted book"), value: DisplayFormat.fileSize(entry.size))
    }

    /// Title above value at every text size (not a `LabeledContent`, which switches layout at accessibility
    /// sizes); one element for VoiceOver. The value uses `secondaryText` (the system's secondary label is below
    /// 4.5:1, docs/ACCESSIBILITY.md).
    /// `online` adds the "From Open Library" caption.
    private func row(_ title: Text, value: String, online: Bool = false) -> some View {
        DetailRow(title: title, value: value, caption: online ? Self.fromOpenLibraryText : nil)
    }

    static let fromOpenLibraryText = Text("From Open Library", comment: "Caption on a book detail that was found online")

    /// The caption under a value found online (subtle: footnote, secondary colour).
    static var fromOpenLibrary: some View {
        fromOpenLibraryText
            .font(.footnote)
            .foregroundStyle(.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Collections (#164)

    /// The collections the book is in, each with a button that takes it out (the book stays in the Library), then
    /// *Add to Collection…* (the picker).
    @ViewBuilder
    private func collections(_ entry: LibraryEntry) -> some View {
        let memberships = library.collections.collections(containing: entry.documentHash)
        if memberships.isEmpty {
            Text("This book isn’t in any collection.", comment: "Book details, Collections: the book is in no collection")
                .font(.body)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("bookDetailNoCollection")
        }
        ForEach(memberships) { collection in
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondaryText)
                    .accessibilityHidden(true)
                Text(verbatim: collection.name)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("bookDetailCollection")
                Button {
                    library.removeBooks([entry.documentHash], fromCollection: collection.id)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.body)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(verbatim: CollectionText.removeTitle(collection.name)))
                .accessibilityIdentifier("bookDetailRemoveFromCollection")
            }
        }
        Button { showCollectionPicker = true } label: {
            Label(CollectionText.addTitle, systemImage: "folder.badge.plus").modifier(ActionLabel())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("bookDetailAddToCollection")
    }

    // MARK: Sync (#167)

    @ViewBuilder
    private func bookSync(_ entry: LibraryEntry) -> some View {
        Toggle(isOn: Binding(get: { entry.syncsProgress },
                             set: { library.setSyncEnabled($0, hash: entry.documentHash) })) {
            Text("Sync Progress for This Book",
                 comment: "Per-book switch in the book details: whether this book's reading position syncs with the sync service")
                .font(.body)
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("bookDetailSyncToggle")
        if let note = bookSyncNote(entry) {
            note
                .font(.footnote)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("bookDetailSyncNote")
        }
    }

    /// Why the book's progress does not sync, if it does not: its switch is off. (A book outside the Readest
    /// library gets no Sync section at all; the actions say why under Upload to Readest.)
    private func bookSyncNote(_ entry: LibraryEntry) -> Text? {
        guard !entry.syncsProgress else { return nil }
        return Text("Nothing about this book is sent to the sync service. Its progress stays on your iPhone and Apple Watch.",
                    comment: "Book details: shown under 'Sync Progress for This Book' when it is off")
    }

    /// The books linked to a row of the Readest library (nil = unknown: Readest not connected or no listing yet).
    /// Reads the observable Readest model, so the view updates when an upload or refresh changes the rows.
    private var readestLinkedHashes: Set<String>? { readest?.linkedHashes(in: library.entries) }

    // MARK: Actions

    static let readableRed = UIColor { traits in
        UIColor.systemRed.resolvedColor(with: UITraitCollection(traitsFrom: [traits,
                                                                            UITraitCollection(accessibilityContrast: .high)]))
    }

    /// The Readest row the Library pairs this book with (nil without Readest).
    private func cloudRow(_ entry: LibraryEntry) -> ReadestCloudBook? {
        readest?.isAvailable == true ? readest?.cloudBook(for: entry, in: library.entries) : nil
    }

    private func readStatusMark(_ entry: LibraryEntry) -> ReadStatusMark? {
        ReadStatusActions.mark(of: entry, cloud: cloudRow(entry))
    }

    private func watchState(_ entry: LibraryEntry) -> BookWatchState {
        connectivity.bookState(for: entry)
    }

    @ViewBuilder
    private func actions(_ entry: LibraryEntry) -> some View {
        let state = watchState(entry)
        let readestOn = readest?.isAvailable == true
        let inReadest = readestOn && readest?.cloudBook(for: entry, in: library.entries) != nil
        let isUploading = readest?.uploading.contains(entry.documentHash) == true
        if state == .removedOnWatch || (connectivity.status.canSend && state != .sending) {
            Button { sendToWatch(entry) } label: {
                Label(state.sendActionTitle, systemImage: "applewatch.and.arrow.forward").modifier(ActionLabel())
            }
            .buttonStyle(.borderless)
        }
        if isUploading {
            HStack(spacing: 8) {
                ProgressView()
                Text("Uploading to Readest…").font(.body)
            }
            .frame(minHeight: 44)
        } else if readestOn && !inReadest && entry.canUploadToReadest {
            Button {
                Task { await readest?.upload(entry, from: library) }
            } label: {
                Label("Upload to Readest", systemImage: "icloud.and.arrow.up").modifier(ActionLabel())
            }
            .buttonStyle(.borderless)
            // Readest syncs only books in its library (#167): say so here, where the user can fix it, instead of
            // a Sync section whose switch could not make this book sync.
            if BookDetailSyncRules.isOutsideLibrary(hash: entry.documentHash, activeConnectorID: activeSyncConnectorID,
                                                    readestLinked: readestLinkedHashes) {
                Text("Progress for this book syncs once it is in your Readest library.",
                     comment: "Book details: footnote under 'Upload to Readest' when Readest is the sync service and the book is not in the user's Readest library")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("bookDetailNotInLibraryNote")
            }
        }
        let finished = readStatusMark(entry)?.isFinished == true
        Button {
            ReadStatusActions.set(finished ? .unread : .finished, entry: entry, cloud: cloudRow(entry),
                                  library: library, readest: readest)
        } label: {
            Label(ReadStatusActions.toggleTitle(isFinished: finished),
                  systemImage: ReadStatusActions.toggleImage(isFinished: finished)).modifier(ActionLabel())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("bookDetailReadStatus")
        if !OnlineMetadataMerge.missing(details: entry.details, hasEPUBCover: entry.hasEPUBCover).isEmpty {
            // An explicit, one-off lookup: works whether or not Find Missing Details Online is on.
            Button { showOnlineLookup = true } label: {
                Label("Find Details Online", systemImage: "text.magnifyingglass").modifier(ActionLabel())
            }
            .buttonStyle(.borderless)
            .accessibilityHint(Text("Looks this book up on Open Library. You choose what to add."))
            .accessibilityIdentifier("bookDetailFindOnline")
        }
        if entry.online != nil {
            Button { library.removeOnlineDetails(hash: entry.documentHash) } label: {
                Label("Remove Online Details", systemImage: "arrow.uturn.backward").modifier(ActionLabel())
            }
            .buttonStyle(.borderless)
            .accessibilityHint(Text("Shows only the details from the book file again."))
            .accessibilityIdentifier("bookDetailRemoveOnline")
        }
        if inReadest {
            Button { library.delete(entry) } label: {
                Label("Remove Download", systemImage: "xmark.icloud").modifier(ActionLabel())
            }
            .buttonStyle(.borderless)
        }
        Button(role: .destructive) {
            deletion.request(entry, inReadest: inReadest)
        } label: {
            // The increased-contrast red: system red text on a white row is about 3.6:1, below 4.5:1.
            Label("Delete", systemImage: "trash").foregroundStyle(Color(uiColor: Self.readableRed)).modifier(ActionLabel())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("bookDetailDelete")
    }
}

/// An action row's label: body text that wraps at every size, the full row width as hit area, at least 44 pt tall.
/// Whether word lookup on the watch has a dictionary for the book's language: nothing when it does or when
/// the language is unknown, a Download button when the catalog has one, a note when none exists. No modal.
struct BookDictionaryRow: View {
    let language: String?
    @ObservedObject var manager: DictionaryManager

    var body: some View {
        let installedLanguages = Set(manager.installedInfos.values.map(\.language))
        switch DictionaryCatalog.availability(forBookLanguage: language, installedLanguages: installedLanguages) {
        case .installed, .unknownLanguage:
            EmptyView()
        case .unavailable(let code):
            DetailRow(title: Text("Dictionary", comment: "Book detail label: the word-lookup dictionary for the book's language"),
                      value: Self.unavailableText(DictionaryManager.languageName(code)))
                .accessibilityIdentifier("bookDetailNoDictionary")
        case .downloadable(let descriptor):
            downloadable(descriptor)
        }
    }

    /// The note shown when the catalog has no dictionary for the language ("No Greek dictionary is available yet, ...").
    static func unavailableText(_ languageName: String) -> String {
        String(localized: "No \(languageName) dictionary is available yet, so word lookup on Apple Watch can’t define words in this book.",
               comment: "Book detail: no downloadable dictionary exists for the book's language; the placeholder is a language name")
    }

    @ViewBuilder
    private func downloadable(_ descriptor: DictionaryDescriptor) -> some View {
        let name = DictionaryManager.languageName(descriptor.language)
        VStack(alignment: .leading, spacing: 6) {
            DetailRow(title: Text("Dictionary", comment: "Book detail label: the word-lookup dictionary for the book's language"),
                      value: String(localized: "Word lookup on Apple Watch needs the \(name) dictionary.",
                                    comment: "Book detail: the book's language has a dictionary that is not downloaded; the placeholder is a language name"))
            switch manager.phases[descriptor.id] {
            case .downloading(let fraction)?:
                ProgressView(value: fraction) { Text("Downloading…").font(.footnote) }
            case .converting(let fraction)?:
                ProgressView(value: fraction) { Text("Preparing for Apple Watch…").font(.footnote) }
            case nil:
                Button { manager.download(descriptor) } label: {
                    Label(String(localized: "Download \(name) Dictionary",
                                 comment: "Book detail button; the placeholder is a language name"),
                          systemImage: "arrow.down.circle")
                        .modifier(ActionLabel())
                }
                .buttonStyle(.borderless)
                .accessibilityHint(Text("Downloads and installs this dictionary on your iPhone and Apple Watch."))
                .accessibilityIdentifier("bookDetailDownloadDictionary")
            }
        }
    }
}

struct ActionLabel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.body)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }
}

/// The pending steps of deleting a book, shared by the Library and the detail screen.
struct BookDeletion {
    /// A local-only book: "Delete Book?".
    var entry: LibraryEntry?
    /// A local book that is also in Readest: ask "this iPhone only" or "Readest too".
    var choice: LibraryEntry?
    /// Deleting from Readest needs its own, explicit confirmation.
    var readestBook: ReadestCloudBook?
    /// The local copy to delete too once the Readest deletion is confirmed ("Delete from Readest Too").
    var readestLocal: LibraryEntry?

    mutating func request(_ entry: LibraryEntry, inReadest: Bool) {
        if inReadest { choice = entry } else { self.entry = entry }
    }
}

/// The delete confirmations (this iPhone only, Readest too, and the explicit Readest confirmation).
struct BookDeletionDialogs: ViewModifier {
    @ObservedObject var library: LibraryStore
    let readest: ReadestLibraryModel?
    @Binding var deletion: BookDeletion

    func body(content: Content) -> some View {
        content
        .confirmationDialog(deleteTitle(deletion.entry), isPresented: Binding(get: { deletion.entry != nil },
                                                                              set: { if !$0 { deletion.entry = nil } }),
                            titleVisibility: .visible, presenting: deletion.entry) { entry in
            Button("Delete Book", role: .destructive) { library.delete(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The book is also removed from your Apple Watch, together with its reading position there.")
        }
        .confirmationDialog(deleteTitle(deletion.choice),
                            isPresented: Binding(get: { deletion.choice != nil },
                                                 set: { if !$0 { deletion.choice = nil } }),
                            titleVisibility: .visible, presenting: deletion.choice) { entry in
            Button("Delete from This iPhone Only") { library.delete(entry) }
            Button("Delete from Readest Too", role: .destructive) {
                let book = readest?.cloudBook(for: entry, in: library.entries)
                // Present the explicit confirmation once this dialog has gone.
                Task {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    deletion.readestLocal = entry
                    deletion.readestBook = book
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Deleting it from this iPhone also removes it from your Apple Watch. It stays in Readest, so you can download it again.")
        }
        .alert(readestDeleteTitle, isPresented: Binding(get: { deletion.readestBook != nil },
                                                        set: { if !$0 { deletion.readestBook = nil; deletion.readestLocal = nil } }),
               presenting: deletion.readestBook) { book in
            Button("Delete from Readest", role: .destructive) {
                let local = deletion.readestLocal
                Task {
                    await readest?.deleteFromReadest(book)
                    if let local, readest?.cloudBook(hash: book.hash) == nil { library.delete(local) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The book is removed from your Readest account and from every device that syncs with it. This can’t be undone.")
        }
    }

    private func deleteTitle(_ entry: LibraryEntry?) -> String {
        guard let entry else { return "" }
        return String(localized: "Delete “\(entry.title)”?", comment: "Confirmation title; the placeholder is the book title")
    }

    private var readestDeleteTitle: String {
        guard let book = deletion.readestBook else { return "" }
        return String(localized: "Delete “\(book.title)” from Readest?", comment: "Confirmation title; the placeholder is the book title")
    }
}

/// Whether the book details show the per-book sync switch (#167). Pure, so it is unit-tested (LogicTests).
enum BookDetailSyncRules {
    /// Whether the book is known to be outside the active service's library: the service keeps one (on the
    /// iPhone only Readest does, and `readestLinked` is its link list) and the book is not in it. An unknown link
    /// (nil) is not "outside". The same rule as the watch reader menu (`BookSyncSettings.isOutsideLibrary`).
    static func isOutsideLibrary(hash: String, activeConnectorID: String?, readestLinked: Set<String>?) -> Bool {
        BookSyncSettings(readestLinked: readestLinked)
            .isOutsideLibrary(hash, requiresLibraryLink: activeConnectorID == ReadestConnectorFactory.id)
    }

    /// The Sync section is shown while a service is set up, except for a book known to be outside its library:
    /// there the switch could not make the book sync, on or off.
    static func showsSyncSection(hash: String, activeConnectorID: String?, readestLinked: Set<String>?) -> Bool {
        activeConnectorID != nil
            && !isOutsideLibrary(hash: hash, activeConnectorID: activeConnectorID, readestLinked: readestLinked)
    }
}

/// The active sync service's id (`SyncConnectorDescriptor.id`), nil while sync is off. Set by the app.
private struct ActiveSyncConnectorIDKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var activeSyncConnectorID: String? {
        get { self[ActiveSyncConnectorIDKey.self] }
        set { self[ActiveSyncConnectorIDKey.self] = newValue }
    }
}
