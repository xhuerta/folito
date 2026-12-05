import SwiftUI
import Accessibility
import ReaderCore

/// The reader menu's row that opens the highlight list, with how many there are. VoiceOver reads it as one
/// element ("All Highlights, 3").
struct HighlightsLinkLabel: View {
    let count: Int

    var body: some View {
        HStack {
            Label("All Highlights", systemImage: "list.bullet")
            Spacer(minLength: 4)
            Text(count, format: .number)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The book's highlights (#165), newest first: chapter, the first words of the passage and how far into the book
/// it starts. A tap opens the book there; swipe left (or the VoiceOver action) deletes one.
struct HighlightsView: View {
    @ObservedObject var model: ReaderViewModel
    /// Jumps to the highlight and closes the reader menu.
    let onSelect: (Highlight) -> Void

    var body: some View {
        List {
            if model.highlights.isEmpty {
                Text("No highlights in this book.",
                     comment: "Shown in the highlight list of the reader menu once every highlight was deleted")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("noHighlights")
            } else {
                ForEach(model.highlights.items) { highlight in
                    HighlightRowView(highlight: highlight,
                                     onSelect: { onSelect(highlight) },
                                     onDelete: { model.deleteHighlight(id: highlight.id) })
                }
                .onDelete { model.deleteHighlights(atOffsets: $0) }
            }
        }
        .navigationTitle(Text("Highlights", comment: "Title of the reader menu's list of the book's highlighted passages"))
    }
}

/// One highlight: the chapter (when it has a title), the passage's first words and the percentage, all wrapping
/// at large Dynamic Type sizes. VoiceOver reads the three as one button, with a Delete action next to the swipe.
struct HighlightRowView: View {
    let highlight: Highlight
    let onSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 2) {
                if let chapter = highlight.chapterTitle {
                    Text(chapter)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                        .lineLimit(2)
                }
                Text(highlight.snippet)
                    .lineLimit(3)
                Text(ReadingProgressFormat.percent(highlight.percentage))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityHint(Text("Opens the book at this highlight.",
                                comment: "VoiceOver hint of a highlight in the reader menu's highlight list"))
        .accessibilityAction(named: Text("Delete Highlight")) { onDelete() }
        .accessibilityIdentifier("highlightRow")
    }
}

/// The highlight picker's state: the selection (`HighlightSelection`, ReaderCore) and the Digital Crown value
/// that drives its cursor, one detent per word, like the word lookup's cursor.
@MainActor
final class HighlightPickerModel: ObservableObject {
    @Published private(set) var selection: HighlightSelection
    /// Raw crown value; the cursor is the nearest word.
    @Published var crown: Double {
        didSet {
            let index = WordLookupModel.wordIndex(forCrownValue: crown, wordCount: selection.words.count)
            if index != selection.cursor { selection.setCursor(index) }
        }
    }
    private let haptics: HapticPlaying

    init(selection: HighlightSelection, haptics: HapticPlaying = WatchHaptics()) {
        self.selection = selection
        self.crown = Double(selection.cursor)
        self.haptics = haptics
    }

    var hasWords: Bool { selection.hasWords }
    var isChoosingEnd: Bool { selection.phase == .end }
    var maxCrown: Double { Double(max(selection.words.count - 1, 1)) }
    var canStepBack: Bool { selection.canStepBack }
    var canStepForward: Bool { selection.canStepForward }

    /// Snaps the crown onto the cursor's detent (when the picker takes the crown back).
    func resyncCrown() {
        let snapped = WordLookupModel.crownValue(snapping: crown, wordCount: selection.words.count)
        if crown != snapped { crown = snapped }
    }

    /// Moves the cursor by `delta` words (buttons and VoiceOver), with a click when it moved.
    @discardableResult
    func step(_ delta: Int) -> Bool {
        guard selection.step(delta) else { return false }
        crown = Double(selection.cursor)
        haptics.play(.cursorMoved)
        return true
    }

    func adjust(_ direction: AccessibilityAdjustmentDirection) {
        switch direction {
        case .increment: step(1)
        case .decrement: step(-1)
        @unknown default: break
        }
    }

    /// The word under the cursor becomes the start of the highlight.
    func confirmStart() {
        selection.confirmStart()
        haptics.play(.highlightStartSet)
    }

    /// The selected passage, once its start is set.
    var rangeToSave: HighlightRange? { isChoosingEnd ? selection.range : nil }

    /// "Word 3 of 12" while choosing the start, "4 words selected" while choosing the end.
    var positionText: String {
        if isChoosingEnd {
            return String(localized: "\(selection.selectedWordCount) words selected",
                          comment: "Highlight picker: how many words the highlight covers so far")
        }
        return String(localized: "Word \(selection.cursor + 1) of \(selection.words.count)",
                      comment: "Position of the selected word in the paragraph")
    }

    /// What VoiceOver reads for the cursor: the word, then its position or the size of the selection.
    var accessibilityValue: String {
        if isChoosingEnd {
            return String(localized: "\(selection.currentWord), \(selection.selectedWordCount) words selected",
                          comment: "VoiceOver value of the highlight picker's cursor while choosing the end: the word under it and how many words are selected")
        }
        return String(localized: "\(selection.currentWord), word \(selection.cursor + 1) of \(selection.words.count)",
                      comment: "VoiceOver value of the word cursor: the selected word and its position")
    }

    /// The words around the cursor: the selection tinted and underlined, the cursor black on yellow and bold (as in
    /// the word lookup), so the cue never relies on colour alone.
    func attributedContext() -> AttributedString? {
        guard let context = selection.context() else { return nil }
        var result = AttributedString(context.hasMoreBefore ? "\u{2026}" : "")
        for run in context.runs {
            var piece = AttributedString(run.text)
            if run.isCursor {
                piece.backgroundColor = .yellow
                piece.foregroundColor = .black
                piece.inlinePresentationIntent = .stronglyEmphasized
            } else if run.isSelected {
                piece.backgroundColor = Color.yellow.opacity(0.35)
                // Typed: the SwiftUI attribute (UIKit's takes NSUnderlineStyle).
                let underline: Text.LineStyle = Text.LineStyle(pattern: .solid)
                piece.underlineStyle = underline
            }
            result += piece
        }
        if context.hasMoreAfter { result += AttributedString("\u{2026}") }
        return result
    }
}

/// Sheet: choose a passage word by word, then save it as a highlight (#165).
///
/// The same mechanics as the word lookup's picker (`WordPickerView`): the Digital Crown moves a cursor over the
/// words, one detent each, the previous / next buttons and VoiceOver's swipe up / down move it without the crown.
/// First the cursor picks the start word (*Set Start*), then the end word; the selection is shown as it grows,
/// and it may run on into the following paragraphs of the chapter. *Save* keeps it, *Cancel* closes the sheet.
struct HighlightPickerSheet: View {
    @StateObject private var model: HighlightPickerModel
    @Environment(\.dismiss) private var dismiss
    let onSave: (HighlightRange) -> Void

    init(selection: HighlightSelection, onSave: @escaping (HighlightRange) -> Void) {
        _model = StateObject(wrappedValue: HighlightPickerModel(selection: selection))
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.hasWords {
                    HighlightPickerView(model: model) { range in
                        onSave(range)
                        dismiss()
                    }
                } else {
                    ContentUnavailableView("No Words", systemImage: "highlighter",
                                           description: Text("This paragraph has no words to highlight.",
                                                             comment: "Highlight picker opened on a paragraph without words"))
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("highlightCancelButton")
                }
            }
        }
    }
}

struct HighlightPickerView: View {
    @ObservedObject var model: HighlightPickerModel
    let onSave: (HighlightRange) -> Void
    @ScaledMetric(relativeTo: .body) private var arrowSize: CGFloat = 40
    /// The crown drives the cursor, so the cursor must hold the focus (see `WordPickerView`).
    @FocusState private var cursorFocused: Bool
    @State private var isOnScreen = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 6) {
            ViewThatFits(in: .vertical) {
                cursor(contextLines: 6)
                cursor(contextLines: 3)
                cursor(contextLines: 2)
                cursor(contextLines: 1)
                ScrollView { cursor(contextLines: 1) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            controls
                .layoutPriority(1)
        }
        .navigationTitle(model.isChoosingEnd
                         ? Text("End", comment: "Title of the highlight picker while choosing the last word of the highlight")
                         : Text("Start", comment: "Title of the highlight picker while choosing the first word of the highlight"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            isOnScreen = true
            reclaimCrown()
        }
        .onDisappear { isOnScreen = false }
        .onChange(of: cursorFocused) { focused in
            if !focused { reclaimCrown() }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { reclaimCrown() }
        }
    }

    private func reclaimCrown() {
        guard isOnScreen else { return }
        model.resyncCrown()
        cursorFocused = true
    }

    private var controls: some View {
        VStack(spacing: 2) {
            Text(model.positionText)
                .font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityHidden(true)
                .accessibilityIdentifier("highlightPickerPosition")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    arrow(-1)
                    primaryButton.layoutPriority(1)
                    arrow(1)
                }
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        arrow(-1)
                        Spacer(minLength: 0)
                        arrow(1)
                    }
                    primaryButton
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func arrow(_ delta: Int) -> some View {
        Button {
            model.step(delta)
            cursorFocused = true
        } label: {
            Label(delta < 0 ? "Previous Word" : "Next Word",
                  systemImage: delta < 0 ? "chevron.backward" : "chevron.forward")
                .labelStyle(.iconOnly)
                .font(.footnote.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .frame(width: arrowSize, height: arrowSize)
        .disabled(delta < 0 ? !model.canStepBack : !model.canStepForward)
        .accessibilityIdentifier(delta < 0 ? "highlightPreviousWordButton" : "highlightNextWordButton")
    }

    @ViewBuilder
    private var primaryButton: some View {
        if model.isChoosingEnd {
            Button {
                if let range = model.rangeToSave { onSave(range) }
            } label: {
                Text("Save", comment: "Highlight picker: saves the selected passage as a highlight")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .frame(minHeight: arrowSize)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHint(Text("Saves the selected passage as a highlight.",
                                    comment: "VoiceOver hint of Save in the highlight picker"))
            .accessibilityIdentifier("highlightSaveButton")
        } else {
            Button {
                model.confirmStart()
                cursorFocused = true
                AccessibilityNotification.Announcement(String(localized: "Start set. Now choose the last word.",
                                                              comment: "VoiceOver announcement after Set Start in the highlight picker"))
                    .post()
            } label: {
                Text("Set Start", comment: "Highlight picker: makes the word under the cursor the first word of the highlight")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .frame(minHeight: arrowSize)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHint(Text("Makes this word the start of the highlight.",
                                    comment: "VoiceOver hint of Set Start in the highlight picker"))
            .accessibilityIdentifier("highlightSetStartButton")
        }
    }

    /// The word under the cursor and the selection around it. One adjustable VoiceOver element.
    private func cursor(contextLines: Int) -> some View {
        VStack(spacing: 2) {
            Text(model.selection.currentWord)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let context = model.attributedContext() {
                Text(context)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .lineLimit(contextLines)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .focusable()
        .focused($cursorFocused)
        .onAppear { reclaimCrown() }
        .digitalCrownRotation($model.crown, from: 0, through: model.maxCrown, by: 1,
                              sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Selected word"))
        .accessibilityValue(Text(model.accessibilityValue))
        .accessibilityHint(model.isChoosingEnd
                           ? Text("Swipe up or down to move the end of the highlight.",
                                  comment: "VoiceOver hint of the highlight picker's cursor while choosing the end")
                           : Text("Swipe up or down to choose another word."))
        .accessibilityAdjustableAction { model.adjust($0) }
        .accessibilityIdentifier("highlightCursor")
    }
}

/// Announces the outcome of saving a highlight and plays the haptic.
enum HighlightFeedback {
    @MainActor
    static func saved(_ result: HighlightList.AddResult?) {
        switch result {
        case .added?:
            WatchHaptics().play(.highlightSaved)
            AccessibilityNotification.Announcement(String(localized: "Highlight saved",
                                                          comment: "VoiceOver announcement after saving a highlight"))
                .post()
        case .duplicate?:
            AccessibilityNotification.Announcement(String(localized: "Already highlighted",
                                                          comment: "VoiceOver announcement when the chosen passage is highlighted already"))
                .post()
        case nil:
            break
        }
    }

    @MainActor
    static func removed(_ didRemove: Bool) {
        guard didRemove else { return }
        AccessibilityNotification.Announcement(String(localized: "Highlight removed",
                                                      comment: "VoiceOver announcement after the Remove Highlight action on a paragraph"))
            .post()
    }
}

#Preview("Highlight picker") {
    HighlightPickerSheet(selection: HighlightSelection(segments: [
        .init(chapterIndex: 0, blockIndex: 0,
              text: "It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.")
    ], language: "en")) { _ in }
}
