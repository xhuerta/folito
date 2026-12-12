import StoreKit
import SwiftUI
import UniformTypeIdentifiers
import ReaderCore

struct LibraryView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var connectivity: PhoneConnectivity
    var sendToWatch: (LibraryEntry) -> Void
    /// Asks for an App Store rating when it is due (nil in previews).
    var reviewPrompt: ReviewPromptModel? = nil
    /// The welcome tour is open over the Library.
    var isOnboardingShown = false
    @Environment(\.requestReview) private var requestReview
    /// The Readest side of the library (nil in previews and when the app did not inject it).
    @Environment(ReadestLibraryModel.self) private var readest: ReadestLibraryModel?
    @State private var showImporter = false
    @State private var deletion = BookDeletion()
    @State private var showOtherSamples = false
    @State private var showCatalogs = false
    /// The Catalogs list and catalog downloads; kept while the Library is alive, so a download continues when the
    /// sheet is closed.
    @StateObject private var catalogs = UITesting.makeCatalogStore()
    @State private var showGoogleDrive = false
    /// The Google Drive import (#163, docs/GOOGLE_DRIVE.md); kept while the Library is alive, like `catalogs`. Not
    /// offered when the build has no Google OAuth client (`GoogleDriveStore.isAvailable`).
    @StateObject private var googleDrive = UITesting.makeGoogleDriveStore()
    @AppStorage("library.filter") private var filterRaw = LibraryFilter.all.rawValue
    /// Filter menu: leave finished books out of the list.
    @AppStorage("library.hideFinished") private var hideFinished = false
    /// Sort and Browse menu (#114); throw-away defaults in UI-testing launches (`UITesting.libraryViewDefaults`).
    @AppStorage("library.sort", store: UITesting.libraryViewDefaults)
    private var sortRaw = LibrarySortOrder.recentlyRead.rawValue
    @AppStorage("library.browse", store: UITesting.libraryViewDefaults)
    private var browseRaw = LibraryBrowseMode.books.rawValue
    /// The search field's text: filters the rows as it is typed (title, author, series).
    @State private var query = ""
    /// Collections (#164): the picker for a book's *Add to Collection…*, the Collections screen, the multi-select
    /// screen and the name form of the first collection.
    @State private var collectionTarget: CollectionTarget?
    @State private var showManageCollections = false
    @State private var showSelectBooks = false
    @State private var showNewCollection = false

    /// The search field is shown from this many books on (and while it holds a search): a smaller library fits
    /// on a screen or two.
    static let searchFieldMinimumBooks = 8


    private var filter: LibraryFilter {
        readest?.isAvailable == true ? (LibraryFilter(rawValue: filterRaw) ?? .all) : .all
    }

    /// Every row, local books first (newest first), then the books only in Readest; `bookList` sorts them.
    private var items: [MergedLibraryItem<LibraryEntry>] {
        readest?.merged(library.entries) ?? LibraryMerge.merge(local: library.entries, hash: \.documentHash, cloud: [])
    }

    private var sortOrder: LibrarySortOrder { LibrarySortOrder(rawValue: sortRaw) ?? .recentlyRead }
    private var browseMode: LibraryBrowseMode { LibraryBrowseMode(rawValue: browseRaw) ?? .books }

    /// A row with what search, sort and browse know about it, worked out once per update.
    private struct BrowseRow {
        let item: MergedLibraryItem<LibraryEntry>
        let facts: LibraryBookFacts
    }

    private func browseRows(_ items: [MergedLibraryItem<LibraryEntry>]) -> [BrowseRow] {
        let collections = library.collections
        return items.map {
            BrowseRow(item: $0, facts: LibraryBrowseFacts.facts($0, readStatus: readStatus(of: $0), collections: collections))
        }
    }

    private func isFinished(_ item: MergedLibraryItem<LibraryEntry>) -> Bool {
        readStatus(of: item)?.isFinished == true
    }

    private func readStatus(of item: MergedLibraryItem<LibraryEntry>) -> ReadStatusMark? {
        if let readest { return readest.readStatus(of: item) }
        return item.local?.readStatus
    }

    /// The filter menu is offered with Readest (where to show books from) or once a book is finished.
    private var showsFilterMenu: Bool {
        readest?.isAvailable == true || hideFinished || library.entries.contains(where: \.isFinished)
            || readest?.cloudBooks.contains(where: { $0.isAvailable && $0.readStatusMark?.isFinished == true }) == true
    }

    var body: some View {
        withPresentations(
            bookList
            .readableScrollEdges()
            .navigationTitle("Library")
            .refreshable {
                connectivity.syncWatchState()
                await readest?.refresh()
                await readest?.relinkDownloadedBooks(in: library)
                await readest?.reconcileReadStatus(in: library)
            }
            .task {
                await readest?.refreshIfStale()
                await readest?.relinkDownloadedBooks(in: library)
                await readest?.reconcileReadStatus(in: library)
            }
            .toolbar { toolbarContent }
            .navigationDestination(for: BookDetailRoute.self) { route in
                BookDetailView(hash: route.hash, library: library, connectivity: connectivity, sendToWatch: sendToWatch)
            }
        )
        .modifier(BookDeletionDialogs(library: library, readest: readest, deletion: $deletion))
        .task { library.fillMissingCovers() }
        .task {
            // A calm moment: the Library has been on screen for a little while. Leaving it (opening a book,
            // another tab) cancels this; the moment is checked after the pause.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            reviewPrompt?.requestIfDue(moment: reviewMoment, requestReview: requestReview)
        }
    }

    /// What the Library shows right now, for the rating prompt: never during the welcome tour, a transfer, an
    /// error or sync problem, or while a sheet, dialog or the file picker is open.
    private var reviewMoment: ReviewPromptMoment {
        ReviewPromptMoment(
            isOnboarding: isOnboardingShown,
            isTransferring: library.isImporting || !connectivity.outstandingHashes.isEmpty
                || !connectivity.outstandingDictionaries.isEmpty
                || readest?.downloads.isEmpty == false || readest?.uploading.isEmpty == false,
            showsError: library.importError != nil || readest?.alert != nil || readest?.refreshError != nil
                || readest?.needsSignIn == true,
            isPresentingModal: showImporter || showOtherSamples || showCatalogs || showGoogleDrive || deletion.entry != nil || deletion.choice != nil
                || deletion.readestBook != nil || collectionTarget != nil || showManageCollections || showSelectBooks
                || showNewCollection)
    }

    /// The rows the filter menu lets through, then those the search matches, sorted and grouped as the Sort and
    /// Browse menu says (`LibraryBrowsing`).
    private var bookList: some View {
        let all = browseRows(items)
        let shown = all.filter { filter.includes($0.item.availability) && !(hideFinished && $0.facts.isFinished) }
        let found = LibrarySearch.filter(shown, query: query) { $0.facts }
        let isSearching = !LibrarySearch.terms(query).isEmpty
        return List {
            if all.count >= Self.searchFieldMinimumBooks || !query.isEmpty {
                searchSection
            }
            WatchStatusSection(status: connectivity.status, compact: !all.isEmpty)
            if all.isEmpty {
                emptyLibrarySection
            } else if isSearching && found.isEmpty {
                noResultsSection(hiddenByFilter: !LibrarySearch.filter(all, query: query) { $0.facts }.isEmpty)
            } else if shown.isEmpty {
                emptyFilterSection
            } else {
                if browseMode == .collections && !isSearching {
                    collectionsSection
                }
                bookSections(LibraryBrowsing.sections(found, mode: browseMode, order: sortOrder,
                                                      collections: library.collections.collections) { $0.facts })
            }
            if all.isEmpty, ReadestFooter.hasMessage(readest, hasCloudOnly: false) {
                Section {} footer: { ReadestFooter(readest: readest, hasCloudOnly: false) }
            }
        }
        // Dragging the results closes the keyboard, so every row can be reached while searching.
        .scrollDismissesKeyboard(.immediately)
    }

    /// The search field: a row at the top of the list with a visible label above the field (placeholder text is
    /// below 4.5:1), as in the catalog pages. Not `.searchable`: on iOS 26 the system field (at the bottom of the
    /// screen on iPhone) did not survive pushing a screen from an active search, and every result row pushes the
    /// book's details (PR #193, docs/OPDS.md). A field in the content has no presentation state of its own to
    /// lose; the search stays as typed when the user comes back from a book.
    private var searchSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Search Library", comment: "Library: label of the search field (searches titles, authors and series)")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondaryText)
                        .accessibilityHidden(true)
                    TextField(text: $query, prompt: Text(verbatim: "")) {
                        Text("Search Library", comment: "Library: label of the search field (searches titles, authors and series)")
                    }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    // With a prompt, the label closure is not read by VoiceOver: name the field explicitly.
                    .accessibilityLabel(Text("Search Library", comment: "Library: label of the search field (searches titles, authors and series)"))
                    .accessibilityHint(Text("Finds books by title, author or series.", comment: "VoiceOver hint of the Library's search field"))
                    .accessibilityIdentifier("librarySearchField")
                    if !query.isEmpty {
                        // Borderless: in a List row, plain buttons all fire on a tap anywhere in the row.
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondaryText)
                                .minimumHitArea()
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Clear Search", comment: "Library: button that empties the search field"))
                        .accessibilityIdentifier("librarySearchClear")
                    }
                }
                .frame(minHeight: 44)
            }
        }
    }

    /// *By Collection* (#164): with no collection yet, what collections are and *New Collection*; else the ways to
    /// manage them and to add several books at once. Each button is a row of its own (one tap target per row).
    @ViewBuilder
    private var collectionsSection: some View {
        if library.collections.isEmpty {
            Section {
                CollectionsEmptyState { showNewCollection = true }
            }
        } else {
            Section {
                Button { showManageCollections = true } label: {
                    collectionsToolRow(Text("Manage Collections", comment: "Library, By Collection: opens the screen that creates, renames, reorders and deletes collections"),
                                       systemImage: "folder")
                }
                .accessibilityIdentifier("libraryManageCollections")
                Button { showSelectBooks = true } label: {
                    collectionsToolRow(Text("Add Books to a Collection", comment: "Library, By Collection: opens the screen that chooses several books to add to a collection"),
                                       systemImage: "folder.badge.plus")
                }
                .accessibilityIdentifier("librarySelectForCollection")
            }
        }
    }

    /// One layout at every text size (not a `Label`, whose icon column changes at accessibility sizes in a list).
    private func collectionsToolRow(_ title: Text, systemImage: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
            title
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.body)
        .foregroundStyle(.tint)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    /// The rows offered by *Add Books to a Collection*: every book in the Library, in the current sort order.
    private var selectableBooks: [SelectableBook] {
        LibraryBrowsing.sorted(browseRows(items), by: sortOrder) { $0.facts }.map { row in
            let item = row.item
            return SelectableBook(id: item.hash, title: item.local?.title ?? item.cloud?.title ?? "",
                                  author: item.local?.author ?? item.cloud?.author ?? "")
        }
    }

    /// Nothing matches the search; `hiddenByFilter` when books that match are left out by the filter menu.
    private func noResultsSection(hiddenByFilter: Bool) -> some View {
        Section {
            ContentUnavailableView {
                Label { Text("No Results", comment: "Library: nothing matches the search") } icon: {
                    Image(systemName: "magnifyingglass")
                }
            } description: {
                if hiddenByFilter {
                    Text("The books that match “\(query)” are hidden by the filter. Change it in the filter menu to see them.",
                         comment: "Library search: the matching books are filtered out; the placeholder is the search text")
                        .foregroundStyle(.secondaryText)
                } else {
                    Text("No book’s title, author or series matches “\(query)”. Check the spelling or try another search.",
                         comment: "Library search found nothing; the placeholder is the search text")
                        .foregroundStyle(.secondaryText)
                }
            }
            .accessibilityIdentifier("libraryNoResults")
        }
    }

    /// One section with every row (*All Books*), or a section per author or series (*By Author*, *By Series*).
    /// In the grouped modes the Readest messages are a footer of their own after the last section.
    @ViewBuilder
    private func bookSections(_ sections: [LibrarySection<BrowseRow>]) -> some View {
        if sections.count == 1, sections[0].kind == .all {
            booksSection(sections[0].items.map(\.item))
        } else {
            let hasCloudOnly = sections.contains { $0.items.contains { $0.item.availability == .readestOnly } }
            ForEach(sections) { section in
                Section {
                    bookRows(section.items.map(\.item))
                } header: {
                    sectionHeader(section.kind)
                }
            }
            if ReadestFooter.hasMessage(readest, hasCloudOnly: hasCloudOnly) {
                Section {} footer: { ReadestFooter(readest: readest, hasCloudOnly: hasCloudOnly) }
            }
        }
    }

    /// A section header (the system exposes it as a header): the author or series as written in the books.
    private func sectionHeader(_ kind: LibrarySection<BrowseRow>.Kind) -> some View {
        Group {
            switch kind {
            case .all: Text("Books")
            case .author(let name), .series(let name): Text(verbatim: name)
            case .unknownAuthor: Text(verbatim: BookDisplay.author(from: []))
            case .noSeries: Text("Not in a Series", comment: "Library, By Series: header of the books that belong to no series")
            case .collection(_, let name): Text(verbatim: name)
            case .noCollection: Text("Not in a Collection", comment: "Library, By Collection: header of the books that belong to no collection")
            }
        }
        .foregroundStyle(.secondaryText)
        .accessibilityIdentifier("librarySectionHeader")
    }

    private var emptyLibrarySection: some View {
        Section {
            ContentUnavailableView {
                Label("No Books", systemImage: "books.vertical")
            } description: {
                Text("Import an EPUB file to read it on your Apple Watch. You can also open EPUB files from the Files app or the share sheet. Books are sent to your watch automatically.").foregroundStyle(.secondaryText)
            } actions: {
                // Borderless: in a List row, plain buttons all fire on a tap anywhere in the row.
                Button { showImporter = true } label: { Text("Import EPUB").minimumHitArea() }
                    .buttonStyle(.borderless)
                    .disabled(library.isImporting)
                // A bundled public-domain book, imported like any other (see SampleBooks).
                Button { library.addSample(language: SampleBooks.preferredLanguage) } label: { Text("Add a Sample Book").minimumHitArea() }
                    .buttonStyle(.borderless)
                    .disabled(library.isImporting)
                    .accessibilityIdentifier("libraryAddSample")
                Button {
                    showOtherSamples = true
                } label: {
                    Text("Other Languages…", comment: "Button: choose a sample book in another language")
                        .minimumHitArea()
                }
                .buttonStyle(.borderless)
                .disabled(library.isImporting)
                .accessibilityHint("Shows the sample books in every language.")
                .accessibilityIdentifier("libraryOtherSamples")
            }
        }
    }

    private var emptyFilterSection: some View {
        Section {
            ContentUnavailableView {
                if hideFinished && items.contains(where: { filter.includes($0.availability) }) {
                    Label("No Unfinished Books", systemImage: "checkmark.circle")
                } else if filter == .inReadest {
                    Label("No Books in Readest", systemImage: "icloud")
                } else {
                    Label("No Books on This iPhone", systemImage: "iphone")
                }
            } description: {
                if hideFinished && items.contains(where: { filter.includes($0.availability) }) {
                    Text("Every book here is finished. Turn off Hide Finished in the filter menu to see them.").foregroundStyle(.secondaryText)
                } else if filter == .inReadest {
                    Text("Upload a book from its menu to keep it in your Readest library.").foregroundStyle(.secondaryText)
                } else {
                    Text("Download a book from Readest, or import an EPUB file.").foregroundStyle(.secondaryText)
                }
            }
        }
    }

    /// The footer is only added when it has something to say: an empty section footer is an unlabelled
    /// accessibility element ("Element has no description").
    @ViewBuilder
    private func booksSection(_ shown: [MergedLibraryItem<LibraryEntry>]) -> some View {
        let hasCloudOnly = shown.contains { $0.availability == .readestOnly }
        if ReadestFooter.hasMessage(readest, hasCloudOnly: hasCloudOnly) {
            Section {
                bookRows(shown)
            } header: {
                Text("Books").foregroundStyle(.secondaryText)
            } footer: {
                ReadestFooter(readest: readest, hasCloudOnly: hasCloudOnly)
            }
        } else {
            Section {
                bookRows(shown)
            } header: {
                Text("Books").foregroundStyle(.secondaryText)
            }
        }
    }

    /// Rows are identified by their hash *and* their shape (local / Readest / both, uploading, downloading):
    /// when a row gains or loses a line ("Uploading to Readest…", the download progress) the
    /// List gets a new cell sized for it. Updated in place, the cell kept its old height and, at accessibility
    /// text sizes, squeezed the watch state to one truncated line ("Waiting for…").
    private func bookRows(_ shown: [MergedLibraryItem<LibraryEntry>]) -> some View {
        let rows: [ShapedItem] = shown.map { ShapedItem(id: rowShapeID($0), item: $0) }
        return ForEach(rows) { shaped in
            let item = shaped.item
            if let entry = item.local {
                row(entry, cloud: item.cloud)
            } else if let book = item.cloud {
                cloudRow(book)
            }
        }
    }

    /// The Sort and Browse menu is offered once there are two books to order, and while a choice other than the
    /// default is set (so it can always be put back).
    private var showsSortMenu: Bool {
        items.count >= 2 || sortOrder != .recentlyRead || browseMode != .books
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if showsSortMenu {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Section {
                        Picker(selection: $sortRaw) {
                            Label { Text(Self.name(of: LibrarySortOrder.recentlyRead)) } icon: { Image(systemName: "clock") }
                                .tag(LibrarySortOrder.recentlyRead.rawValue)
                            Label { Text(Self.name(of: LibrarySortOrder.recentlyAdded)) } icon: { Image(systemName: "calendar.badge.plus") }
                                .tag(LibrarySortOrder.recentlyAdded.rawValue)
                            Label { Text(Self.name(of: LibrarySortOrder.title)) } icon: { Image(systemName: "textformat") }
                                .tag(LibrarySortOrder.title.rawValue)
                            Label { Text(Self.name(of: LibrarySortOrder.author)) } icon: { Image(systemName: "person") }
                                .tag(LibrarySortOrder.author.rawValue)
                        } label: {
                            Text("Sort By", comment: "Library: Sort and Browse menu, heading of the sort orders")
                        }
                    } header: {
                        Text("Sort By", comment: "Library: Sort and Browse menu, heading of the sort orders")
                    }
                    Section {
                        Picker(selection: $browseRaw) {
                            Label { Text(Self.name(of: LibraryBrowseMode.books)) } icon: { Image(systemName: "books.vertical") }
                                .tag(LibraryBrowseMode.books.rawValue)
                            Label { Text(Self.name(of: LibraryBrowseMode.authors)) } icon: { Image(systemName: "person.2") }
                                .tag(LibraryBrowseMode.authors.rawValue)
                            Label { Text(Self.name(of: LibraryBrowseMode.series)) } icon: { Image(systemName: "square.stack") }
                                .tag(LibraryBrowseMode.series.rawValue)
                            Label { Text(Self.name(of: LibraryBrowseMode.collections)) } icon: { Image(systemName: "folder") }
                                .tag(LibraryBrowseMode.collections.rawValue)
                        } label: {
                            Text("Browse", comment: "Library: Sort and Browse menu, heading of the browse modes (All Books, By Author, By Series)")
                        }
                    } header: {
                        Text("Browse", comment: "Library: Sort and Browse menu, heading of the browse modes (All Books, By Author, By Series)")
                    }
                } label: {
                    Label { Text("Sort and Browse", comment: "Library toolbar: menu of the sort orders and browse modes") } icon: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                }
                .accessibilityValue(String(localized: "\(Self.name(of: sortOrder)), \(Self.name(of: browseMode))",
                                           comment: "VoiceOver value of the Library's Sort and Browse menu: the sort order, then the browse mode (e.g. Recently Read, All Books)"))
                .accessibilityIdentifier("librarySortMenu")
            }
        }
        if showsFilterMenu {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    if readest?.isAvailable == true {
                        Picker("Show", selection: $filterRaw) {
                            Label("All", systemImage: "books.vertical").tag(LibraryFilter.all.rawValue)
                            Label("On This iPhone", systemImage: "iphone").tag(LibraryFilter.onThisDevice.rawValue)
                            Label("In Readest", systemImage: "icloud").tag(LibraryFilter.inReadest.rawValue)
                        }
                    }
                    Toggle(isOn: $hideFinished) {
                        Label("Hide Finished", systemImage: "checkmark.circle")
                    }
                    .accessibilityIdentifier("libraryHideFinished")
                } label: {
                    Label("Filter", systemImage: filter == .all && !hideFinished ? "line.3.horizontal.decrease.circle"
                                                                                 : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityValue(filterName)
                .accessibilityIdentifier("libraryFilterMenu")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if library.isImporting {
                ProgressView()
                    .accessibilityLabel("Importing book")
            } else {
                // The add menu: a file from the Files app, a book from an OPDS catalog (docs/OPDS.md), or books
                // from Google Drive when this build has a Google OAuth client (docs/GOOGLE_DRIVE.md).
                Menu {
                    Button { showImporter = true } label: {
                        Label("Import EPUB", systemImage: "doc")
                    }
                    Button { showCatalogs = true } label: {
                        Label { Text("Catalogs", comment: "Library add menu: browse OPDS catalogs") } icon: { Image(systemName: "books.vertical") }
                    }
                    .accessibilityIdentifier("libraryCatalogs")
                    if googleDrive.isAvailable {
                        Button { showGoogleDrive = true } label: {
                            Label { Text("Google Drive", comment: "Library add menu: import books from Google Drive") } icon: { Image(systemName: "externaldrive") }
                        }
                        .accessibilityIdentifier("libraryGoogleDrive")
                    }
                } label: {
                    Label { Text("Add Books", comment: "Library toolbar: the + menu (Import EPUB, Catalogs)") } icon: { Image(systemName: "plus") }
                }
                .accessibilityIdentifier("libraryAddMenu")
            }
        }
    }

    /// Sheets, the file importer, alerts and confirmation dialogs of the Library.
    private func withPresentations<Content: View>(_ content: Content) -> some View {
        content
        .sheet(isPresented: $showOtherSamples) {
            SampleBookPicker(library: library) { _ = library.addSample(language: $0) }
        }
        .sheet(isPresented: $showCatalogs) {
            CatalogsView(catalogs: catalogs, library: library)
        }
        .sheet(isPresented: $showGoogleDrive) {
            GoogleDriveView(drive: googleDrive, library: library)
        }
        .sheet(item: $collectionTarget) { target in
            CollectionPicker(target: target, library: library)
        }
        .sheet(isPresented: $showManageCollections) {
            CollectionsManagerView(library: library)
        }
        .sheet(isPresented: $showSelectBooks) {
            BookSelectionView(books: selectableBooks, library: library)
        }
        .sheet(isPresented: $showNewCollection) {
            CollectionNameForm(mode: .create(books: []), library: library)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: BookContentTypes.importable) { result in
            switch result {
            case .success(let url): library.importBook(from: url)
            case .failure: library.importError = .pickerFailed()
            }
        }
        .alert(library.importError?.title ?? "",
               isPresented: Binding(get: { library.importError != nil },
                                    set: { if !$0 { library.importError = nil } }),
               presenting: library.importError) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.message)
        }
        .alert(readest?.alert?.title ?? "",
               isPresented: Binding(get: { readest?.alert != nil },
                                    set: { if !$0 { readest?.alert = nil } }),
               presenting: readest?.alert) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.message)
        }
    }

    static func name(of order: LibrarySortOrder) -> String {
        switch order {
        case .recentlyRead: return String(localized: "Recently Read", comment: "Library sort order (default): the books read most recently first")
        case .recentlyAdded: return String(localized: "Recently Added", comment: "Library sort order: the books added most recently first")
        case .title: return String(localized: "Title", comment: "Library sort order: by title, A to Z")
        case .author: return String(localized: "Author", comment: "Library sort order: by author, A to Z")
        }
    }

    static func name(of mode: LibraryBrowseMode) -> String {
        switch mode {
        case .books: return String(localized: "All Books", comment: "Library browse mode: one list of every book")
        case .authors: return String(localized: "By Author", comment: "Library browse mode: a section per author")
        case .series: return String(localized: "By Series", comment: "Library browse mode: a section per series, books in series order")
        case .collections: return String(localized: "By Collection", comment: "Library browse mode: a section per user collection (#164)")
        }
    }

    private var filterName: String {
        let name: String
        switch filter {
        case .all: name = String(localized: "All", comment: "Library filter: every book")
        case .onThisDevice: name = String(localized: "On This iPhone", comment: "Library filter")
        case .inReadest: name = String(localized: "In Readest", comment: "Library filter")
        }
        guard hideFinished else { return name }
        return String(localized: "\(name), finished hidden",
                      comment: "VoiceOver value of the Library filter menu while Hide Finished is on; the placeholder is the filter name (All, In Readest)")
    }

    private struct ShapedItem: Identifiable {
        let id: String
        let item: MergedLibraryItem<LibraryEntry>
    }

    private func rowShapeID(_ item: MergedLibraryItem<LibraryEntry>) -> String {
        let uploading = readest?.uploading.contains(item.hash) == true
        let downloading = readest?.downloads[item.hash] != nil
        return "\(item.hash)|\(item.availability)|\(uploading)|\(downloading)|\(isFinished(item))"
    }

    /// Delete: a book that is also in Readest asks where to delete it from.
    private func requestDelete(_ entry: LibraryEntry, inReadest: Bool) {
        deletion.request(entry, inReadest: inReadest)
    }

    private func row(_ entry: LibraryEntry, cloud: ReadestCloudBook?) -> some View {
        let state = connectivity.bookState(for: entry)
        // A book deleted on the watch always offers the send action: without a watch at hand it is sent once it can be.
        let canResend = state == .removedOnWatch || (connectivity.status.canSend && state != .sending)
        let readestOn = readest?.isAvailable == true
        let inReadest = readestOn && cloud != nil
        let isUploading = readest?.uploading.contains(entry.documentHash) == true
        let canUpload = readestOn && !inReadest && !isUploading && entry.canUploadToReadest
        let finished = ReadStatusActions.mark(of: entry, cloud: inReadest ? cloud : nil)?.isFinished == true
        let toggleTitle = ReadStatusActions.toggleTitle(isFinished: finished)
        let memberships = library.collections.collections(containing: entry.documentHash)
        // Tapping the row opens the book's details (cover, description, series, actions); the swipe,
        // context-menu and rotor actions stay on the row.
        return NavigationLink(value: BookDetailRoute(hash: entry.documentHash)) {
            BookRow(entry: entry, state: state,
                    transfer: state == .sending ? connectivity.bookTransfers[entry.documentHash] : nil,
                    // No "… left" on a finished book (#169).
                    timeLeft: ReadingTimeEstimator.shownTimeLeft(
                        state == .onWatch ? connectivity.watchTimeRemaining[entry.documentHash] : nil,
                        isFinished: finished),
                    inReadest: inReadest, isUploading: isUploading, isFinished: finished,
                    cover: entry.hasCover == true ? CoverImages.shared.cover(hash: entry.documentHash,
                                                                            in: library.booksDirectory) : nil)
        }
            // VoiceOver reads the row as one element ("title, author, size, watch state"); the swipe and
            // context-menu actions are offered in the Actions rotor.
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("libraryRow")
            .accessibilityActions {
                if canResend {
                    Button(state.sendActionTitle) { sendToWatch(entry) }
                }
                if canUpload {
                    Button("Upload to Readest") { upload(entry) }
                }
                Button(toggleTitle) { toggleFinished(entry, cloud: inReadest ? cloud : nil, finished: finished) }
                Button(CollectionText.addTitle) { chooseCollections(entry.documentHash, title: entry.title) }
                ForEach(memberships) { collection in
                    Button(CollectionText.removeTitle(collection.name)) {
                        library.removeBooks([entry.documentHash], fromCollection: collection.id)
                    }
                }
                if inReadest {
                    Button("Remove Download") { library.delete(entry) }
                }
                Button("Delete") { requestDelete(entry, inReadest: inReadest) }
            }
            .swipeActions(edge: .trailing) {
                // Not `role: .destructive`: the row must stay until the deletion is confirmed.
                Button { requestDelete(entry, inReadest: inReadest) } label: { Label("Delete", systemImage: "trash") }
                    .tint(.red)
                if inReadest {
                    Button { library.delete(entry) } label: { Label("Remove Download", systemImage: "xmark.icloud") }
                        .tint(.gray)
                }
            }
            .swipeActions(edge: .leading) {
                if canResend {
                    Button { sendToWatch(entry) } label: { Label(state.sendActionShortTitle, systemImage: "applewatch.and.arrow.forward") }
                }
                if canUpload {
                    Button { upload(entry) } label: { Label("Upload", systemImage: "icloud.and.arrow.up") }
                        .tint(.blue)
                }
            }
            .contextMenu {
                if canResend {
                    Button { sendToWatch(entry) } label: {
                        Label(state.sendActionTitle, systemImage: "applewatch.and.arrow.forward")
                    }
                }
                if canUpload {
                    Button { upload(entry) } label: { Label("Upload to Readest", systemImage: "icloud.and.arrow.up") }
                }
                Button { toggleFinished(entry, cloud: inReadest ? cloud : nil, finished: finished) } label: {
                    Label(toggleTitle, systemImage: ReadStatusActions.toggleImage(isFinished: finished))
                }
                collectionMenuItems(entry.documentHash, title: entry.title, memberships: memberships)
                if inReadest {
                    Button { library.delete(entry) } label: { Label("Remove Download", systemImage: "xmark.icloud") }
                }
                Button(role: .destructive) { requestDelete(entry, inReadest: inReadest) } label: { Label("Delete", systemImage: "trash") }
            }
    }

    /// Opens the collection picker for one book.
    private func chooseCollections(_ hash: String, title: String) {
        collectionTarget = CollectionTarget(hashes: [hash], title: title)
    }

    /// The context-menu items of collections: *Add to Collection…*, and *Remove from Collection* with the
    /// collections the book is in.
    @ViewBuilder
    private func collectionMenuItems(_ hash: String, title: String, memberships: [BookCollection]) -> some View {
        Button { chooseCollections(hash, title: title) } label: {
            Label(CollectionText.addTitle, systemImage: "folder.badge.plus")
        }
        if !memberships.isEmpty {
            Menu {
                ForEach(memberships) { collection in
                    Button { library.removeBooks([hash], fromCollection: collection.id) } label: {
                        Text(verbatim: collection.name)
                    }
                }
            } label: {
                Label { Text("Remove from Collection", comment: "Book context menu: submenu listing the collections the book is in, to take it out of one") } icon: {
                    Image(systemName: "folder.badge.minus")
                }
            }
        }
    }

    private func toggleFinished(_ entry: LibraryEntry, cloud: ReadestCloudBook?, finished: Bool) {
        ReadStatusActions.set(finished ? .unread : .finished, entry: entry, cloud: cloud, library: library, readest: readest)
    }

    private func toggleFinished(_ book: ReadestCloudBook, finished: Bool) {
        Task { await readest?.setReadStatus(finished ? .unread : .finished, for: book) }
    }

    private func upload(_ entry: LibraryEntry) {
        Task { await readest?.upload(entry, from: library) }
    }

    private func download(_ book: ReadestCloudBook) {
        Task { await readest?.download(book, into: library) }
    }

    /// A book that is only in Readest: tap the row (or its download button) to download it.
    private func cloudRow(_ book: ReadestCloudBook) -> some View {
        let progress = readest?.downloads[book.hash]
        let offline = readest?.isOffline == true
        let finished = book.readStatusMark?.isFinished == true
        let button = Button { download(book) } label: {
            CloudBookRow(book: book, cover: readest?.covers[book.hash], progress: progress, offline: offline,
                         isFinished: finished)
        }
        .disabled(progress != nil)
        return cloudRowActions(cloudRowAccessibility(button, book: book, progress: progress, offline: offline,
                                                     finished: finished),
                               book: book, downloading: progress != nil, finished: finished)
    }

    private func cloudRowAccessibility<Content: View>(_ content: Content, book: ReadestCloudBook,
                                                      progress: Double?, offline: Bool, finished: Bool) -> some View {
        let hint = progress == nil && !offline ? Text("Double-tap to download.") : Text(verbatim: "")
        let status = cloudStatus(progress: progress, offline: offline)
        return content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(book.title), \(book.author)"))
            .accessibilityValue(finished ? String(localized: "Finished, \(status)",
                                                  comment: "VoiceOver value of a finished book that is only in Readest; the placeholder is its download state")
                                         : status)
            .accessibilityHint(hint)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("libraryCloudRow")
    }

    private func cloudRowActions<Content: View>(_ content: Content, book: ReadestCloudBook, downloading: Bool,
                                                finished: Bool) -> some View {
        let toggleTitle = ReadStatusActions.toggleTitle(isFinished: finished)
        let memberships = library.collections.collections(containing: book.hash)
        return content
            .accessibilityActions {
                if !downloading { Button("Download") { download(book) } }
                Button(toggleTitle) { toggleFinished(book, finished: finished) }
                Button(CollectionText.addTitle) { chooseCollections(book.hash, title: book.title) }
                ForEach(memberships) { collection in
                    Button(CollectionText.removeTitle(collection.name)) {
                        library.removeBooks([book.hash], fromCollection: collection.id)
                    }
                }
                Button("Delete from Readest") { deletion.readestBook = book }
            }
            .swipeActions(edge: .trailing) {
                Button { deletion.readestBook = book } label: { Label("Delete", systemImage: "trash") }
                    .tint(.red)
            }
            .swipeActions(edge: .leading) {
                if !downloading {
                    Button { download(book) } label: { Label("Download", systemImage: "icloud.and.arrow.down") }
                        .tint(.blue)
                }
            }
            .contextMenu {
                if !downloading {
                    Button { download(book) } label: { Label("Download", systemImage: "icloud.and.arrow.down") }
                }
                Button { toggleFinished(book, finished: finished) } label: {
                    Label(toggleTitle, systemImage: ReadStatusActions.toggleImage(isFinished: finished))
                }
                collectionMenuItems(book.hash, title: book.title, memberships: memberships)
                Button(role: .destructive) { deletion.readestBook = book } label: {
                    Label("Delete from Readest", systemImage: "trash")
                }
            }
    }

    private func cloudStatus(progress: Double?, offline: Bool) -> String {
        if let progress {
            return String(localized: "Downloading, \(progress.formatted(.percent.precision(.fractionLength(0))))",
                          comment: "VoiceOver value of a book being downloaded from Readest; the placeholder is a percentage")
        }
        if offline {
            return String(localized: "In Readest, not downloaded. Needs an internet connection.",
                          comment: "VoiceOver value of a Readest book while offline")
        }
        return String(localized: "In Readest, not downloaded", comment: "VoiceOver value of a book that is only in Readest")
    }
}

/// A book that is only in Readest, like a not-downloaded file in Files: cover, title, author and a trailing
/// download accessory (`icloud.and.arrow.down`), or the download progress.
private struct CloudBookRow: View {
    let book: ReadestCloudBook
    let cover: UIImage?
    let progress: Double?
    let offline: Bool
    var isFinished = false

    var body: some View {
        // The cover shows at every text size: a layout that switches at `isAccessibilitySize` is replaced under
        // the Dynamic Type audits (docs/ACCESSIBILITY.md).
        HStack(spacing: 12) {
            CoverThumbnail(image: cover, title: book.title, author: book.author)
                .opacity(offline ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: book.title)
                    .font(.headline)
                    .foregroundStyle(offline ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(.primary))
                Text(verbatim: book.author)
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
                Group {
                    if let progress {
                        Text("Downloading… \(progress.formatted(.percent.precision(.fractionLength(0))))",
                             comment: "Status of a book being downloaded from Readest; the placeholder is a percentage")
                    } else if offline {
                        Text("Needs an internet connection to download")
                    } else {
                        Text("In Readest")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondaryText)
                if isFinished { FinishedBadge() }
            }
            Spacer(minLength: 8)
            Group {
                if let progress {
                    DownloadRing(fraction: progress)
                } else {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.title3)
                        .foregroundStyle(offline ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(.tint))
                }
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// Determinate progress ring (the circular `ProgressView` style is indeterminate on iOS).
private struct DownloadRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 3)
            Circle().trim(from: 0, to: max(0.02, fraction))
                .stroke(.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 24, height: 24)
        .animation(.linear(duration: 0.2), value: fraction)
        .accessibilityHidden(true)
    }
}

/// Under the book list: Readest states (offline, refresh error, sign in again).
private struct ReadestFooter: View {
    let readest: ReadestLibraryModel?
    let hasCloudOnly: Bool

    /// True when `body` shows a message (sign in again, offline, or a refresh error).
    @MainActor
    static func hasMessage(_ readest: ReadestLibraryModel?, hasCloudOnly: Bool) -> Bool {
        guard let readest else { return false }
        if readest.needsSignIn { return true }
        guard readest.isAvailable else { return false }
        return (readest.isOffline && hasCloudOnly) || readest.refreshError != nil
    }

    var body: some View {
        if let readest {
            VStack(alignment: .leading, spacing: 6) {
                if readest.needsSignIn {
                    Text("To see your Readest library here, sign out of Readest in Settings › Progress Sync and sign in again.")
                } else if readest.isAvailable {
                    if readest.isOffline && hasCloudOnly {
                        Label("You’re offline. Books in Readest need a connection to download.", systemImage: "wifi.slash")
                    } else if let error = readest.refreshError {
                        Label {
                            Text(verbatim: error)
                        } icon: {
                            Image(systemName: "exclamationmark.icloud")
                        }
                    }
                }
            }
            .foregroundStyle(.secondaryText)
        }
    }
}

/// One library row: title, author, then watch state, time left (once the watch reports it) and size (stacked at accessibility text sizes).
private struct BookRow: View {
    let entry: LibraryEntry
    let state: BookWatchState
    /// Progress of the transfer to the watch while `state` is `.sending` (nil until the first reading).
    var transfer: WatchTransferProgress? = nil
    /// Reading time left as estimated by the watch; nil until the book has been opened there.
    var timeLeft: TimeInterval? = nil
    /// Also in the user's Readest library: a small `checkmark.icloud`, like a downloaded item in Files.
    var inReadest = false
    var isUploading = false
    /// Marked as finished (here, on the watch or in Readest): a check mark with the word "Finished".
    var isFinished = false
    /// The stored cover; nil draws the placeholder.
    var cover: UIImage? = nil

    var body: some View {
        // The cover shows at every text size, as in the Readest rows (CloudBookRow).
        HStack(spacing: 12) {
            CoverThumbnail(image: cover, title: entry.title, author: entry.author)
            details
        }
        .padding(.vertical, 2)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title)
                .font(.headline)
            Text(entry.author)
                .font(.subheadline)
                .foregroundStyle(.secondaryText)
            WrappingHStack(spacing: 12, lineSpacing: 4) {
                // Not a `Label`: in a list, a label's icon column changes at accessibility sizes, and the Text
                // clipped audit, which re-renders the screen at other sizes, flagged the state (docs/ACCESSIBILITY.md).
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: transfer?.systemImage ?? state.systemImage)
                        .foregroundStyle(state == .onWatch ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondaryText))
                        .accessibilityHidden(true)
                    // The visible percentage follows every update; VoiceOver gets it in 5 % steps, so a
                    // focused row is not re-read on every change.
                    Text(verbatim: transfer?.text() ?? state.text)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Text(verbatim: transfer?.accessibilityText() ?? state.text))
                }
                if let timeLeft {
                    Text(DisplayFormat.timeLeft(timeLeft))
                        .accessibilityLabel(Text(DisplayFormat.timeLeft(timeLeft, style: .full)))
                }
                // The Readest icon stays next to the size, so the two never wrap apart.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(DisplayFormat.fileSize(entry.size))
                    if inReadest && !isUploading {
                        Image(systemName: "checkmark.icloud")
                            .accessibilityLabel(Text("In Readest"))
                    }
                }
                if isFinished { FinishedBadge() }
                if entry.isSample { SampleBadge() }
                if isUploading {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Uploading to Readest…")
                    }
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondaryText)
            if let transfer {
                TransferBar(transfer: transfer)
            }
        }
    }
}

/// The "Finished" mark of a Library row: a check mark and the word, so it is never colour only; VoiceOver reads
/// "Finished" as part of the row.
struct FinishedBadge: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .accessibilityHidden(true)
            Text("Finished", comment: "Library row and book details: the book has been read to the end")
        }
        .font(.footnote)
        .foregroundStyle(.secondaryText)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("finishedBadge")
    }
}

/// The determinate bar under a book or dictionary being sent to the watch, with the *Waiting for Apple Watch*
/// hint while the transfer is not moving. The bar itself is hidden from VoiceOver: the row's text carries the
/// percentage.
struct TransferBar: View {
    let transfer: WatchTransferProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: transfer.fraction)
                .progressViewStyle(.linear)
                .tint(transfer.isWaiting ? Color.secondary : Color.accentColor)
                // Moves smoothly between two readings, which are `progressInterval` apart.
                .animation(.linear(duration: PhoneConnectivity.progressInterval), value: transfer.fraction)
                .accessibilityHidden(true)
            if transfer.isWaiting {
                Text(verbatim: WatchTransferProgress.waitingHint)
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Lays its children out left to right and wraps to a new line when the next one does not fit, at every text
/// size. A switch between an `HStack` and a `VStack` at `isAccessibilitySize` is replaced under the Dynamic Type
/// audits, which flagged the whole row (docs/ACCESSIBILITY.md, "Layouts that switch at a fixed text size").
private struct WrappingHStack: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, arrangement.frames) {
            // Only the width is fixed: a wrapped text takes the height it needs at any size, never a measured one.
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    /// Frames relative to the top leading corner; each child is centred vertically on its line.
    private func arrange(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let maxWidth = width ?? .infinity
        let childProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        var frames: [CGRect] = []
        var lines: [(range: Range<Int>, height: CGFloat)] = []
        var lineStart = 0, x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(childProposal)
            if x > 0, x + size.width > maxWidth {
                lines.append((lineStart..<index, lineHeight))
                lineStart = index
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        lines.append((lineStart..<frames.count, lineHeight))
        for line in lines {
            for index in line.range {
                frames[index].origin.y += (line.height - frames[index].height) / 2
            }
        }
        return (CGSize(width: min(usedWidth, maxWidth), height: frames.isEmpty ? 0 : y + lineHeight), frames)
    }
}

/// Top of the Library: what the user needs to know about the Apple Watch.
private struct WatchStatusSection: View {
    let status: WatchStatus
    /// The library has books: "No Apple Watch" and "Folito Isn’t on Your Apple Watch" are a short notice above
    /// them. An empty library has room for the full card.
    var compact = false

    var body: some View {
        switch status {
        case .unsupported, .activating:
            EmptyView()
        case .notPaired:
            Section {
                WatchNotice(title: Text("No Apple Watch"), systemImage: "applewatch.slash",
                            message: Text("Pair an Apple Watch with this iPhone to read on your wrist. Books you import stay here and are sent once a watch is paired."),
                            compact: compact)
            }
        case .appNotInstalled:
            Section {
                WatchNotice(title: Text("Folito Isn’t on Your Apple Watch"), systemImage: "applewatch",
                            message: Text("Open the Watch app on this iPhone, find Folito under Available Apps and tap Install. Your books are sent automatically once it’s installed."),
                            compact: compact)
            }
        case .ready(let reachable):
            Section {
                if reachable {
                    Label("Apple Watch connected", systemImage: "applewatch.radiowaves.left.and.right")
                } else {
                    Label("Books are sent to your Apple Watch in the background.", systemImage: "applewatch")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondaryText)
        }
    }
}

/// Why books are not reaching a watch: the system's empty-state card, or (`compact`) a short notice with the same
/// title and text that leaves the screen to the books. The notice is one layout at every text size: the icon sits
/// beside the title and the text wraps under both at full width. It is not a `Label`: in a list, a label's icon
/// column changes at accessibility sizes, and the Dynamic Type and Text clipped audits, which re-render the screen
/// at other sizes, flagged both texts (docs/ACCESSIBILITY.md).
private struct WatchNotice: View {
    let title: Text
    let systemImage: String
    let message: Text
    let compact: Bool

    var body: some View {
        if compact {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: systemImage)
                        .foregroundStyle(.secondaryText)
                        .accessibilityHidden(true)
                    title
                }
                .font(.headline)
                message
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("libraryWatchNotice")
        } else {
            ContentUnavailableView {
                Label { title } icon: { Image(systemName: systemImage) }
            } description: {
                message.foregroundStyle(.secondaryText)
            }
        }
    }
}

#Preview {
    NavigationStack {
        LibraryView(library: LibraryStore(rootDirectory: FileManager.default.temporaryDirectory
                        .appendingPathComponent("preview-library")),
                    connectivity: PhoneConnectivity(), sendToWatch: { _ in })
    }
}

private extension View {
    /// Borderless buttons only hit-test their text; keep the 44 pt minimum target.
    func minimumHitArea() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
}
