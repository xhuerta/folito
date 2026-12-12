import SwiftUI
import ReaderCore

/// The Google Drive sheet (Library › + › Google Drive, #163, docs/GOOGLE_DRIVE.md): *Choose Books in Google Drive…*
/// (Google's sign-in and file picker in a browser window), the picked files with what happened to each, *Update*
/// for a file that changed since it was imported, *Check for Updates* and *Sign Out of Google Drive*.
///
/// Cards in a `ScrollView`, like the Catalogs list and the book details (one layout at every text size; see
/// docs/ACCESSIBILITY.md). Opening the sheet contacts nothing.
struct GoogleDriveView: View {
    @ObservedObject var drive: GoogleDriveStore
    @ObservedObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmSignOut = false

    var body: some View {
        NavigationStack {
            Group {
                if drive.isAvailable {
                    content
                } else {
                    ContentUnavailableView {
                        Label { Text("Google Drive Isn’t Available", comment: "Google Drive: title when this build has no Google sign-in") } icon: {
                            Image(systemName: "externaldrive.badge.xmark")
                        }
                    } description: {
                        Text("This build of Folito isn’t set up to sign in to Google.", comment: "Google Drive: the build has no Google OAuth client")
                            .foregroundStyle(.secondaryText)
                    }
                }
            }
            .navigationTitle(Text("Google Drive", comment: "Title of the Google Drive import screen"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    // An icon bar button, like the other sheets: a text bar button keeps a fixed font size.
                    Button { dismiss() } label: {
                        Label { Text("Done", comment: "Button: close the Google Drive sheet") } icon: { Image(systemName: "xmark") }
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("googleDriveDone")
                }
            }
            .alert(drive.alert?.title ?? "",
                   isPresented: Binding(get: { drive.alert != nil }, set: { if !$0 { drive.alert = nil } }),
                   presenting: drive.alert) { _ in
                Button("OK", role: .cancel) {}
            } message: { error in
                Text(error.message)
            }
            .confirmationDialog(Text("Sign Out of Google Drive?", comment: "Google Drive: confirmation title before signing out"),
                                isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button(role: .destructive) { Task { await drive.signOut() } } label: {
                    Text("Sign Out", comment: "Google Drive: confirms signing out")
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Folito forgets your Google sign-in and which books came from Google Drive. The books stay in your library.",
                     comment: "Google Drive: explanation in the sign-out confirmation")
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    DetailCard {
                        Text("Choose books in your Google Drive to add them to your library and your Apple Watch. Folito can see only the files you choose.",
                             comment: "Google Drive: explanation at the top of the screen")
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                        chooseRow
                    }
                    Text("Supported formats: \(formats). To add the books in a folder, open the folder in the file picker and select them; a folder itself can’t be chosen.",
                         comment: "Google Drive: note under the Choose Books button; the placeholder is a list of formats such as EPUB, KEPUB, TXT")
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .padding(.horizontal, 4)
                }
                if !drive.items.isEmpty {
                    DetailCard(title: Text("Books from Google Drive", comment: "Google Drive: header of the list of picked or checked files")) {
                        ForEach(drive.items) { item in
                            itemRow(item)
                            if item.id != drive.items.last?.id { Divider() }
                        }
                    }
                }
                if drive.isSignedIn || !drive.ledger.records.isEmpty {
                    accountCard
                }
                Text("Folito contacts Google only when you choose books, update them, check for updates or sign out. It reads only the files you choose and uploads nothing. Your Google sign-in is kept in this iPhone’s Keychain.",
                     comment: "Google Drive: privacy note at the bottom of the screen")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .readableScrollEdges()
    }

    /// "EPUB, KEPUB, TXT, …" in the user's language (`ListFormatter`).
    private var formats: String {
        let names = BookFormat.allCases.filter { BookImporter.supportedFormats.contains($0) }.map(\.displayName)
        return ListFormatter.localizedString(byJoining: names)
    }

    @ViewBuilder
    private var chooseRow: some View {
        switch drive.activity {
        case .choosing:
            progressRow(Text("Opening Google Drive…", comment: "Google Drive: the browser window for sign-in and picking files is open"))
        case .importing:
            progressRow(Text("Adding books…", comment: "Google Drive: picked files are being downloaded and imported"))
        case .checking:
            progressRow(Text("Checking for updates…", comment: "Google Drive: the imported books are being checked for newer versions"))
        case .idle:
            Button { Task { await drive.chooseBooks(into: library) } } label: {
                ListActionLabel(Text("Choose Books in Google Drive…", comment: "Google Drive: opens Google's sign-in and file picker"),
                                systemImage: "doc.badge.plus")
                    .modifier(ActionLabel())
            }
            .buttonStyle(.borderless)
            .accessibilityHint(Text("Opens Google in a browser window to sign in and choose files.",
                                    comment: "Google Drive: VoiceOver hint of Choose Books in Google Drive"))
            .accessibilityIdentifier("googleDriveChoose")
        }
    }

    private func progressRow(_ text: Text) -> some View {
        HStack(spacing: 8) {
            ProgressView()
            text.font(.body).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("googleDriveProgress")
    }

    private func itemRow(_ item: GoogleDriveItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name.isEmpty ? "…" : item.name)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: Self.symbol(for: item.state)).accessibilityHidden(true)
                    Self.status(for: item.state)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.subheadline)
                .foregroundStyle(.secondaryText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("googleDriveItem")
            if case .updateAvailable = item.state {
                Button { Task { await drive.update(item, in: library) } } label: {
                    ListActionLabel(Text("Update", comment: "Google Drive: replaces a book with the newer version from Google Drive"),
                                    systemImage: "arrow.down.circle")
                        .modifier(ActionLabel())
                }
                .buttonStyle(.borderless)
                .disabled(drive.isBusy)
                .accessibilityLabel(Text("Update “\(item.name)”", comment: "Google Drive: VoiceOver label of the Update button; the placeholder is the file name"))
                .accessibilityHint(Text("Downloads the newer version and replaces the book in your library.",
                                        comment: "Google Drive: VoiceOver hint of the Update button"))
                .accessibilityIdentifier("googleDriveUpdate")
            }
        }
    }

    private var accountCard: some View {
        DetailCard(title: Text("Google Account", comment: "Google Drive: header of the card with Check for Updates and Sign Out")) {
            if drive.isSignedIn, !drive.importedRecords(in: library).isEmpty {
                Button { Task { await drive.checkForUpdates(in: library) } } label: {
                    ListActionLabel(Text("Check for Updates", comment: "Google Drive: checks the books imported from Google Drive for newer versions"),
                                    systemImage: "arrow.clockwise")
                        .modifier(ActionLabel())
                }
                .buttonStyle(.borderless)
                .disabled(drive.isBusy)
                .accessibilityHint(Text("Looks for newer versions of the books you added from Google Drive.",
                                        comment: "Google Drive: VoiceOver hint of Check for Updates"))
                .accessibilityIdentifier("googleDriveCheck")
                Divider()
            }
            Button(role: .destructive) { confirmSignOut = true } label: {
                Text("Sign Out of Google Drive", comment: "Google Drive: removes the Google sign-in and the Drive bookkeeping, keeps the books")
                    .foregroundStyle(.destructiveText)
                    .modifier(ActionLabel())
            }
            .buttonStyle(.borderless)
            .disabled(drive.isBusy)
            .accessibilityIdentifier("googleDriveSignOut")
        }
    }

    static func symbol(for state: GoogleDriveItem.State) -> String {
        switch state {
        case .waiting, .downloading: return "arrow.down.circle"
        case .imported, .updated, .alreadyInLibrary, .upToDate: return "checkmark.circle"
        case .updateAvailable: return "arrow.triangle.2.circlepath"
        case .unsupported, .unavailable: return "minus.circle"
        case .failed: return "exclamationmark.triangle"
        }
    }

    /// The status line of a row; text, never colour alone.
    static func status(for state: GoogleDriveItem.State) -> Text {
        switch state {
        case .waiting: return Text("Waiting…", comment: "Google Drive: a picked file not downloaded yet")
        case .downloading: return Text("Downloading…", comment: "Google Drive: a picked file is being downloaded and imported")
        case .imported: return Text("Added to your library", comment: "Google Drive: a picked file was imported")
        case .updated: return Text("Updated", comment: "Google Drive: a book was replaced by the newer version from Google Drive")
        case .alreadyInLibrary: return Text("Already in your library", comment: "Google Drive: a picked file was imported before and has not changed")
        case .upToDate: return Text("Up to date", comment: "Google Drive: Check for Updates found no newer version of this book")
        case .updateAvailable: return Text("A newer version is in Google Drive", comment: "Google Drive: the file changed since it was imported")
        case .unsupported: return Text("Not a book format Folito can import", comment: "Google Drive: a picked file is not in a supported format (or is a folder or a Google Doc)")
        case .unavailable: return Text("No longer available in Google Drive", comment: "Google Drive: status of a file that was deleted or is no longer shared with Folito")
        case .failed(let message): return Text(verbatim: message)
        }
    }
}
