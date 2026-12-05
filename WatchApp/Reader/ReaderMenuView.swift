import SwiftUI
import Accessibility
import ReaderCore

/// Sheet shown from the reader: text size, dictionary, bookmarks and the way to the chapter list.
struct ReaderMenuView: View {
    @ObservedObject var model: ReaderViewModel
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var typography: TypographyModel
    /// Why the sync glyph on the options button is showing (offline, account rejected, server error), shown
    /// at the top of the menu; nil when there is nothing to explain.
    var syncNote: String? = nil
    /// Asks the reader to open the word lookup for the block at the top of the screen once this sheet is gone.
    var onLookup: () -> Void = {}
    /// Asks the reader to open the highlight picker at the reading line once this sheet is gone (#165).
    var onHighlight: () -> Void = {}
    /// Asks the reader to start auto-scroll once this sheet is gone (#67).
    var onAutoScroll: () -> Void = {}
    @AppStorage(ReaderSettings.showTimeRemainingKey) private var showTimeRemaining = true
    /// True while "Go to Synced Position" is fetching the remote position.
    @State private var fetchingSyncedPosition = false
    /// Why "Go to Synced Position" did not jump (no position on the service, or it could not be reached).
    @State private var syncedPositionNote: Text?

    var body: some View {
        NavigationStack {
            List {
                // Top of the menu, not over the page: the reading view keeps every point for the text.
                // The percentage always shows; the time left joins it when it is on and known.
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        ReadingProgressLine(text: model.progressText())
                        if showTimeRemaining, let remaining = model.timeRemaining {
                            TimeRemainingLine(value: remaining)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                if let syncNote {
                    Section {
                        Label {
                            Text(syncNote).font(.footnote)
                        } icon: {
                            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath").foregroundStyle(.tint)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("syncNote")
                    }
                }
                Section("Text") {
                    TextSizeStepper()
                    NavigationLink("Typography", value: SettingsRoute.typography)
                        .accessibilityIdentifier("typographyLink")
                }
                Section("Dictionary") {
                    Button {
                        onLookup()
                        dismiss()
                    } label: {
                        Label("Look Up a Word", systemImage: "character.book.closed")
                    }
                }
                // Sync is forward only, like Readest and KOReader (#112): the open-time prompt only offers a
                // position that is ahead. This is the way back to one that is behind. Hidden while sync is off
                // and for a book that does not sync (#167); the per-book row further down says why.
                if model.canGoToSyncedPosition {
                    Section("Sync") {
                        Button {
                            goToSyncedPosition()
                        } label: {
                            Label("Go to Synced Position", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(fetchingSyncedPosition)
                        .accessibilityLabel(Text("Go to Synced Position"))
                        .accessibilityHint(Text("Jumps to the position saved on the sync service, even if it is earlier in the book.",
                                                comment: "VoiceOver hint of 'Go to Synced Position' in the reader menu"))
                        .accessibilityIdentifier("goToSyncedPositionButton")
                        if let syncedPositionNote {
                            syncedPositionNote
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("syncedPositionNote")
                        }
                    }
                }
                // Next to the chapters (#65): mark the line at the top of the screen, and the book's list.
                Section("Bookmarks") {
                    AddBookmarkButton(isBookmarked: model.isCurrentPositionBookmarked) {
                        if case .added? = model.addBookmark() { bookmarkAdded() }
                    }
                    if !model.bookmarks.isEmpty {
                        NavigationLink {
                            BookmarksView(model: model) { bookmark in
                                model.jump(to: bookmark)
                                dismiss()
                            }
                        } label: {
                            BookmarksLinkLabel(count: model.bookmarks.count)
                        }
                        .accessibilityIdentifier("bookmarksLink")
                    }
                }
                // Highlights (#165), next to the bookmarks: choose a passage word by word, and the book's list.
                Section(header: Text("Highlights", comment: "Reader menu section: highlighted passages")) {
                    Button {
                        onHighlight()
                        dismiss()
                    } label: {
                        Label(title: { Text("Highlight…", comment: "Reader menu button: opens the picker that chooses a passage to highlight") },
                              icon: { Image(systemName: "highlighter") })
                    }
                    .accessibilityHint(Text("Chooses a passage word by word with the Digital Crown.",
                                            comment: "VoiceOver hint of 'Highlight…' in the reader menu"))
                    .accessibilityIdentifier("highlightButton")
                    if !model.highlights.isEmpty {
                        NavigationLink {
                            HighlightsView(model: model) { highlight in
                                model.jump(to: highlight)
                                dismiss()
                            }
                        } label: {
                            HighlightsLinkLabel(count: model.highlights.count)
                        }
                        .accessibilityIdentifier("highlightsLink")
                    }
                }
                // Auto-scroll (#67), below the bookmarks: the text size stays the sheet's first row. Starts once the
                // sheet is gone; while it is on (running or paused) the same row stops it. Behind a feature flag
                // (off: no row at all).
                if FeatureFlags.autoScroll {
                    Section("Auto-Scroll") {
                        Button {
                            if model.isAutoScrollActive {
                                model.stopAutoScroll()
                            } else {
                                onAutoScroll()
                            }
                            dismiss()
                        } label: {
                            if model.isAutoScrollActive {
                                Label("Stop Auto-Scroll", systemImage: "stop.circle")
                            } else {
                                Label("Start Auto-Scroll", systemImage: "play.circle")
                            }
                        }
                        .accessibilityValue(Text("Speed \(model.autoScrollLevel) of \(AutoScroll.levelCount)",
                                                 comment: "Auto-scroll speed level, e.g. 'Speed 3 of 7' (badge and VoiceOver value)"))
                        .accessibilityHint(model.isAutoScrollActive ? Text("") :
                                            Text("Scrolls the text by itself. Turn the Digital Crown to change the speed, tap to pause.",
                                                 comment: "VoiceOver hint of 'Start Auto-Scroll' in the reader menu"))
                        .accessibilityIdentifier("autoScrollButton")
                    }
                }
                // Read status (#113): the same choice as the offer at the end of the book. Below the text size, which the
                // sheet keeps as its first row.
                Section {
                    Button {
                        model.setFinished(!model.isFinished)
                    } label: {
                        if model.isFinished {
                            Label("Mark as Unread", systemImage: "circle")
                        } else {
                            Label("Mark as Finished", systemImage: "checkmark.circle")
                        }
                    }
                    .accessibilityIdentifier("readStatusButton")
                }
                // Per-book sync (#167), only while a sync service is set up. Below the existing rows, so the text
                // size stays the sheet's first row and the Sync section keeps its place. A book the iPhone reported
                // outside the Readest library gets a note instead of the switch: switched on or off, it could not
                // sync, so a switch would only pretend.
                if model.isSyncConfigured {
                    if model.isOutsideSyncLibrary {
                        Section {
                            BookNotInLibraryNote(serviceName: model.syncServiceName)
                        }
                    } else {
                        Section {
                            Toggle(isOn: Binding(get: { model.isSyncSwitchedOn },
                                                 set: { model.setSyncSwitchedOn($0) })) {
                                Text("Sync Progress for This Book",
                                     comment: "Per-book switch in the watch reader menu: whether this book's reading position syncs with the sync service")
                            }
                            .accessibilityIdentifier("bookSyncToggle")
                        } footer: {
                            BookSyncFootnote(isOn: model.isSyncSwitchedOn, serviceName: model.syncServiceName)
                        }
                    }
                }
                // One row instead of the whole chapter list (#172), so a long book keeps the sheet short. It pushes
                // the list, which opens on the current chapter; a tap there jumps and closes the sheet.
                if !model.flat.contents.isEmpty {
                    Section {
                        NavigationLink {
                            ChaptersView(model: model) { row in
                                if let start = row.startIndex {
                                    model.jump(to: start, characterOffset: row.characterOffset)
                                    dismiss()
                                }
                            }
                        } label: {
                            ChaptersLinkLabel(currentTitle: model.currentContentsTitle)
                        }
                        .accessibilityHint(Text("Lists the book's chapters.",
                                                comment: "VoiceOver hint of the Chapters row in the reader menu, which opens the chapter list"))
                        .accessibilityIdentifier("chaptersLink")
                    }
                }
            }
            // "Options", not "Contents": the sheet holds the text size, typography, the dictionary and the bookmarks
            // as well as the chapters, and it is opened from the Reading Options button.
            .navigationTitle(Text("Options", comment: "Title of the reading options sheet opened from the reader"))
            .navigationDestination(for: SettingsRoute.self) { $0.destination }
        }
    }

    /// Confirms a new bookmark: a success haptic, and VoiceOver says so (the button's label changes too).
    private func bookmarkAdded() {
        WatchHaptics().play(.bookmarkAdded)
        AccessibilityNotification.Announcement(String(localized: "Bookmark added",
                                                      comment: "VoiceOver announcement after adding a bookmark in the reader menu"))
            .post()
    }

    private func goToSyncedPosition() {
        fetchingSyncedPosition = true
        syncedPositionNote = nil
        Task {
            let result = await model.goToSyncedPosition()
            fetchingSyncedPosition = false
            switch result {
            case .jumped:
                dismiss()
            case .alreadyThere:
                syncedPositionNote = Text("Already at the synced position.",
                                          comment: "Shown under 'Go to Synced Position' when the reader already is at the position the sync service has")
            case .noPosition:
                syncedPositionNote = Text("No synced position for this book yet.",
                                          comment: "Shown under 'Go to Synced Position' when the sync service has no position for the book")
            case .failed:
                syncedPositionNote = Text("Couldn't reach the sync service. Try again later.",
                                          comment: "Shown under 'Go to Synced Position' when fetching the position failed")
            }
        }
    }
}

/// The open book is not in the user's library on the sync service (#167; only Readest keeps one): shown instead of
/// "Sync Progress for This Book".
struct BookNotInLibraryNote: View {
    /// The active service's display name. Only Readest keeps a library today (`requiresLibraryLink`), but the
    /// note names whichever service it is, like `BookSyncFootnote`.
    let serviceName: String

    var body: some View {
        Text("Not in your \(serviceName) library — progress stays on this watch. Upload it to \(serviceName) from the iPhone to sync.",
             comment: "Watch reader menu, instead of the per-book sync switch: the open book is not in the user's library on the sync service, so its position does not sync. Both placeholders are the sync service, e.g. Readest")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("bookSyncNote")
    }
}

/// One line under "Sync Progress for This Book" saying what it does (on) or that the book stays here (off).
struct BookSyncFootnote: View {
    let isOn: Bool
    /// The active service's display name ("Readest", "KOReader Sync").
    let serviceName: String

    var body: some View {
        text
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("bookSyncFootnote")
    }

    private var text: Text {
        if isOn {
            return Text("Keeps your reading position in sync with \(serviceName).",
                        comment: "Watch reader menu, under the per-book sync switch when it is on; the placeholder is the sync service, e.g. Readest or KOReader Sync")
        }
        return Text("Sync is off for this book. Its progress stays on this Apple Watch.",
                    comment: "Watch reader menu: the user turned off Sync Progress for This Book")
    }
}

/// "43% read": how far into the book the reader is, worded as in the book's Library row. VoiceOver reads it
/// as it is ("43 percent read"), as its own element above the time left.
struct ReadingProgressLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tint)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("readingProgress")
    }
}

/// "12 min left in chapter · 3 hr, 20 min in book": secondary text that wraps at large Dynamic Type sizes;
/// VoiceOver reads it as full sentences ("12 minutes left in chapter. 3 hours, 20 minutes left in book.").
struct TimeRemainingLine: View {
    let value: ReadingTimeRemaining

    var body: some View {
        Text(TimeRemainingFormat.line(value))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .listRowBackground(Color.clear)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(TimeRemainingFormat.spoken(value)))
            .accessibilityIdentifier("timeRemaining")
    }
}

/// Reader body size stepper used in the reader menu, in Settings and in Typography. VoiceOver reads it as
/// "Text Size, 16 points" and adjusts it with swipe up / down (it is exposed as a Stepper).
struct TextSizeStepper: View {
    @EnvironmentObject private var typography: TypographyModel

    var body: some View {
        let size = Int(typography.value.fontSize)
        SettingStepperRow(title: Text("Text Size")) {
            CrownFreeStepper(value: typography.binding(\.fontSize), in: ReaderTypography.fontSizeRange, step: 1) {
                SettingStepperValue(Text("\(size) pt", comment: "Reader text size in typographic points, e.g. '16 pt'"))
            }
            .accessibilityLabel(Text("Text Size"))
            .accessibilityValue(Text("\(size) points", comment: "VoiceOver value of the reader text size"))
            .accessibilityIdentifier("textSizeStepper")
        }
    }
}

/// A − value + control that looks like the watch Stepper but never takes the Digital Crown.
///
/// The system Stepper is crown-focusable: while the crown scrolled a List past it (the reader menu, Settings,
/// Typography), the Stepper grabbed the crown and changed the value instead. Here
/// the − and + are plain buttons, which the crown ignores, so the crown only scrolls the list. VoiceOver still
/// gets a real, adjustable Stepper through `accessibilityRepresentation` (swipe up / down), so its label,
/// value, identifier and element type are unchanged.
struct CrownFreeStepper<Content: View>: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    @ViewBuilder var label: Content
    /// Height and width of the − / + tap targets: the watchOS minimum, scaled with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var buttonSize: CGFloat = 40

    init(value: Binding<Double>, in range: ClosedRange<Double>, step: Double, @ViewBuilder label: () -> Content) {
        _value = value
        self.range = range
        self.step = step
        self.label = label()
    }

    var body: some View {
        HStack(spacing: 2) {
            button(-1)
            label.frame(maxWidth: .infinity)
            button(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityRepresentation {
            Stepper(value: $value, in: range, step: step) { label }
        }
    }

    private func button(_ direction: Double) -> some View {
        let target = Self.stepped(value, by: direction * step, in: range)
        return Button { value = target } label: {
            Image(systemName: direction < 0 ? "minus" : "plus")
                .font(.body.weight(.semibold))
                .frame(width: buttonSize, height: buttonSize)
                .background(Circle().fill(.quaternary))
                .contentShape(Circle())
        }
        // Plain: in a List row, each button keeps its own tap area instead of the row firing both.
        .buttonStyle(.plain)
        .disabled(target == value)
        .accessibilityHidden(true)
    }

    /// `value` moved by `delta` and clamped to `range`.
    static func stepped(_ value: Double, by delta: Double, in range: ClosedRange<Double>) -> Double {
        min(max(value + delta, range.lowerBound), range.upperBound)
    }
}

/// A watch Stepper row that stays legible at every Dynamic Type size. The watch Stepper lays its label out in
/// the narrow column between the − and + buttons, so a title there ("Tamaño del texto" at a large text size)
/// broke letter by letter. The title goes on its own full-width line above the control instead, and the
/// Stepper only carries the short value. The title is hidden from VoiceOver: the Stepper's own label says it.
struct SettingStepperRow<Control: View>: View {
    let title: Text
    @ViewBuilder var control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            title
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .allowsTightening(true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            control
        }
    }
}

/// The value shown between the − and + buttons of a `SettingStepperRow`: one line, shrunk rather than
/// wrapped when it does not fit, so it is never broken mid-word.
struct SettingStepperValue: View {
    let text: Text

    init(_ text: Text) { self.text = text }

    var body: some View {
        text
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity)
    }
}
