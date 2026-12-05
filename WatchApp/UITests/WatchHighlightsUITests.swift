import XCTest

/// Highlights in the reader (#165): *Reading Options › Highlight…* opens the picker, *Set Start* on the word at the
/// reading line, two words further with the next-word button, *Save*; the paragraph then reads "Highlighted",
/// *All Highlights* lists the passage (screenshots `watch-highlight-picker` and `watch-highlights`), a tap opens the
/// book there, and swipe to delete removes it. Runs with the other watch UI tests (`accessibility.yml`, or a
/// targeted run of `FolitoWatchUITests/WatchHighlightsUITests`).
final class WatchHighlightsUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    @MainActor
    func testSelectSaveListJumpAndDelete() {
        let app = WatchUI.launch(seedSampleBook: true, extraArguments: ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"])
        WatchUI.openReader(app)
        WatchUI.openReaderMenu(app)
        guard WatchUI.openHighlightPicker(app) else { return }

        // Select: the start word (the heading's first word, at the reading line), then two words further.
        let cursor = WatchUI.element("highlightCursor", in: app)
        XCTAssertTrue(cursor.waitForExistence(timeout: 5))
        XCTAssertTrue(cursor.value.map { "\($0)" }?.hasPrefix("Down") ?? false,
                      "the cursor starts on the word at the reading line: \(String(describing: cursor.value))")
        WatchUI.element("highlightSetStartButton", in: app).tap()
        let save = WatchUI.element("highlightSaveButton", in: app)
        XCTAssertTrue(save.waitForExistence(timeout: 5), "Set Start turns the button into Save")
        let next = WatchUI.element("highlightNextWordButton", in: app)
        next.tap()
        next.tap()
        let three = NSPredicate(format: "value CONTAINS %@", "3 words selected")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: three, object: cursor)], timeout: 5),
                       .completed, "the selection grows word by word: \(String(describing: cursor.value))")
        attachScreenshot("watch-highlight-picker", app)
        save.tap()

        // Saved: back in the text, the heading reads as highlighted.
        XCTAssertTrue(WatchUI.element("readerOptionsButton", in: app).waitForExistence(timeout: 8),
                      "Save closes the picker")
        let highlighted = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'readerBlock' AND value == 'Highlighted'")).element(boundBy: 0)
        XCTAssertTrue(highlighted.waitForExistence(timeout: 5),
                      "the highlighted paragraph is announced as highlighted. Tree:\n\(app.debugDescription)")

        // List: the passage with its chapter and percentage.
        WatchUI.openReaderMenu(app)
        guard WatchUI.openHighlights(app) else { return }
        let row = WatchUI.element("highlightRow", in: app)
        XCTAssertTrue(row.label.contains("Down the Rabbit-Hole"), "the row reads the passage: \(row.label)")
        XCTAssertTrue(row.label.contains("%"), "the row reads its place in the book: \(row.label)")
        sleep(1)
        attachScreenshot("watch-highlights", app)

        // Jump: a tap closes the menu and shows the book.
        row.tap()
        XCTAssertTrue(WatchUI.element("readerOptionsButton", in: app).waitForExistence(timeout: 5),
                      "Opening a highlight should close the menu and show the book")
        XCTAssertFalse(row.exists, "the highlight list is gone with the menu")

        // Delete: swipe left on the row, then Delete.
        WatchUI.openReaderMenu(app)
        guard WatchUI.openHighlights(app) else { return }
        let again = WatchUI.element("highlightRow", in: app)
        again.swipeLeft()
        // watchOS draws the swipe action as a trash icon whose label is the symbol's name ("trash"), not "Delete"
        // (CI job 145660522518); accept either.
        let delete = app.buttons.matching(NSPredicate(format: "label IN %@", ["Delete", "trash"])).firstMatch
        guard delete.waitForExistence(timeout: 5) else {
            return WatchUI.fail("Swipe to delete offered no Delete button", in: app)
        }
        delete.tap()
        let empty = WatchUI.element("noHighlights", in: app)
        let gone = NSPredicate { _, _ in !again.exists }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: nil)], timeout: 5),
                       .completed, "the highlight is deleted")
        // The list shows its empty state, or (when watchOS pops the list with its link) the menu has no list left.
        XCTAssertTrue(empty.waitForExistence(timeout: 3) || !WatchUI.element("highlightsLink", in: app).exists,
                      "no highlight is left. Tree:\n\(app.debugDescription)")
    }

    @MainActor
    private func attachScreenshot(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
