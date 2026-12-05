import SwiftUI
import UIKit
import ReaderCore

/// The Highlights card of the book details (#165): the passages highlighted on the watch, newest first, each with
/// its chapter and place in the book, and Copy, Share and Delete. Every row has one layout at every text size; the
/// passage is cut (at a word, with "…"), not line-limited, so nothing is clipped.
struct BookHighlightsSection: View {
    let documentHash: String
    @ObservedObject var highlights: HighlightsModel
    /// The highlight waiting for the delete confirmation.
    @State private var pendingDelete: Highlight?

    /// Longer passages are shortened in the card; Copy and Share take the whole passage.
    static let previewLength = 240

    var body: some View {
        let items = highlights.highlights(for: documentHash)
        Group {
            if items.isEmpty {
                Text("No highlights yet. On your Apple Watch, choose Reading Options › Highlight… while reading.",
                     comment: "Book details, Highlights: the book has no highlights; tells how to make one on the watch")
                    .font(.body)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("bookDetailNoHighlights")
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, highlight in
                    if index > 0 { Divider() }
                    row(highlight)
                }
            }
        }
        .confirmationDialog(Text("Delete Highlight?", comment: "Title of the confirmation before deleting a highlight in the book details"),
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { highlight in
            Button(role: .destructive) {
                highlights.delete(id: highlight.id, documentHash: documentHash)
                Announcer.announce(String(localized: "Highlight deleted",
                                          comment: "VoiceOver announcement after deleting a highlight in the book details"))
            } label: {
                Text("Delete Highlight", comment: "Deletes a highlight in the book details (also on the Apple Watch)")
            }
        } message: { _ in
            Text("It’s also deleted on your Apple Watch.",
                 comment: "Message of the confirmation before deleting a highlight in the book details")
        }
    }

    private func row(_ highlight: Highlight) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: Bookmark.snippet(from: highlight.text, at: 0, maxLength: Self.previewLength))
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Self.place(highlight))
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("bookDetailHighlight")
            HStack(spacing: 16) {
                Button {
                    UIPasteboard.general.string = highlight.text
                    Announcer.announce(String(localized: "Passage copied",
                                              comment: "VoiceOver announcement after copying a highlighted passage in the book details"))
                } label: {
                    Label(String(localized: "Copy", comment: "Book details, Highlights: copies the passage"), systemImage: "doc.on.doc")
                        .font(.body)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("bookDetailHighlightCopy")
                ShareLink(item: highlight.text) {
                    Label(String(localized: "Share", comment: "Book details, Highlights: shares the passage"), systemImage: "square.and.arrow.up")
                        .font(.body)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("bookDetailHighlightShare")
                Spacer(minLength: 0)
                Button {
                    pendingDelete = highlight
                } label: {
                    Label(String(localized: "Delete Highlight", comment: "Deletes a highlight in the book details (also on the Apple Watch)"),
                          systemImage: "trash")
                        .labelStyle(.iconOnly)
                        .font(.body)
                        .foregroundStyle(Color(uiColor: BookDetailView.readableRed))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("bookDetailHighlightDelete")
            }
            .buttonStyle(.borderless)
        }
    }

    /// "Down the Rabbit-Hole · 12%", or just the percentage in untitled front matter.
    static func place(_ highlight: Highlight) -> String {
        let percent = DisplayFormat.percent(highlight.percentage)
        guard let chapter = highlight.chapterTitle else { return percent }
        return String(localized: "\(chapter) · \(percent)",
                      comment: "Book details, Highlights: the chapter of a highlight and how far into the book it is, e.g. 'Down the Rabbit-Hole · 12%'")
    }
}
