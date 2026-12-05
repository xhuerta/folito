import XCTest

/// Explicit accessibility checks on the main watch screens, complementing Xcode's automated audit
/// (WatchAccessibilityAuditTests):
/// - every interactive element (button, switch, stepper, slider, link) has a non-empty label that does not
///   look like a raw identifier, SF Symbol name, file name or document hash;
/// - key elements have the expected identifier, element type, label, value and selected state;
/// - at the largest accessibility text size (AX5, `UICTContentSizeCategoryAccessibilityXXXL`) the primary
///   controls of each screen still exist and are hittable.
/// See docs/ACCESSIBILITY.md, "Apple Watch > Automated checks".
final class WatchAccessibilityChecksTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    // MARK: Label checks

    private static let interactiveTypes: Set<XCUIElement.ElementType> = [.button, .switch, .stepper, .slider, .link]

    /// Interactive elements currently in the accessibility tree (on-screen rows of lazy lists only).
    @MainActor
    private func interactiveElements(in app: XCUIApplication) throws -> [XCUIElementSnapshot] {
        var found: [XCUIElementSnapshot] = []
        // On watchOS 26 a SwiftUI Toggle shows up twice: the labelled Switch row, and its knob as an unlabelled
        // Switch child. VoiceOver focuses only the labelled parent, so a control nested in a labelled control of
        // the same type is part of it, not a separate element to label.
        func walk(_ node: XCUIElementSnapshot, labelledAncestorTypes: Set<XCUIElement.ElementType>) {
            let isInteractive = Self.interactiveTypes.contains(node.elementType)
            if isInteractive, !node.frame.isEmpty, !labelledAncestorTypes.contains(node.elementType) { found.append(node) }
            var types = labelledAncestorTypes
            if isInteractive, !node.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                types.insert(node.elementType)
            }
            node.children.forEach { walk($0, labelledAncestorTypes: types) }
        }
        walk(try app.snapshot(), labelledAncestorTypes: [])
        return found
    }

    @MainActor
    private func assertInteractiveElementsAreLabelled(_ app: XCUIApplication, screen: String,
                                                      file: StaticString = #filePath, line: UInt = #line) throws {
        let elements = try interactiveElements(in: app)
        XCTAssertFalse(elements.isEmpty, "\(screen): no interactive element found", file: file, line: line)
        var problems: [String] = []
        for element in elements where !Self.isSystemBackButton(element) {
            let label = element.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let what = "\(element.elementType.rawValue) id='\(element.identifier)' label='\(element.label)' "
                + "value='\(element.value.map { "\($0)" } ?? "")' frame=\(element.frame)"
            if label.isEmpty {
                problems.append("empty label: \(what)")
            } else if Self.looksLikeIdentifier(label) {
                problems.append("identifier-like label: \(what)")
            }
        }
        XCTAssertTrue(problems.isEmpty, "\(screen):\n" + problems.joined(separator: "\n")
                      + (problems.isEmpty ? "" : "\nTree:\n\(app.debugDescription)"), file: file, line: line)
    }

    /// The navigation bar's back chevron is drawn by watchOS (`NavigationStack`), not by the app: it has the
    /// system identifier "BackButton" and, on the watchOS 11 simulator, an empty label in the UI-test tree. The app
    /// cannot set its label, so it is skipped; see docs/ACCESSIBILITY.md.
    static func isSystemBackButton(_ element: XCUIElementSnapshot) -> Bool {
        element.elementType == .button && element.identifier == "BackButton"
    }

    /// True for labels that are clearly not words for people: SF Symbol names ("list.bullet", "gearshape"),
    /// file names ("sample.epub"), identifiers ("libraryRow", "reader_block", "a/b") and hashes.
    /// The app's real labels are Title Case words ("Settings", "Text Size") or titles with spaces.
    static func looksLikeIdentifier(_ label: String) -> Bool {
        if label.rangeOfCharacter(from: .whitespaces) != nil { return false }
        let patterns = [
            #"^[0-9a-fA-F]{16,}$"#,                                   // document hash
            #"(?i)\.(epub|book|json|plist|png|jpe?g|pdf|x?html?)$"#,   // file name
            #"[_/\\]"#,                                                // snake_case, paths
            #"^[a-z][a-z0-9]*(\.[a-z0-9]+)+$"#,                        // SF Symbol name / dotted key
            #"^[a-z]+[A-Z][A-Za-z0-9]*$"#,                             // camelCase identifier
            #"^[a-z]{2,}$"#,                                           // bare lowercase token ("gearshape", "trash")
        ]
        return patterns.contains { label.range(of: $0, options: .regularExpression) != nil }
    }

    func testIdentifierHeuristic() {
        for bad in ["gearshape", "list.bullet", "sample.epub", "libraryRow", "reader_block", "00000000000000000000000000a11ce0"] {
            XCTAssertTrue(Self.looksLikeIdentifier(bad), bad)
        }
        for good in ["Settings", "Text Size", "Reading Options", "Alice’s Adventures in Wonderland, Lewis Carroll, 0% read", "+", "Back"] {
            XCTAssertFalse(Self.looksLikeIdentifier(good), good)
        }
    }

    // MARK: Library

    @MainActor
    func testLibraryEmptyState() throws {
        let app = WatchUI.launch()
        XCTAssertFalse(WatchUI.libraryRow(in: app).exists, "Library should start empty")
        let settings = WatchUI.element("settingsButton", in: app)
        XCTAssertTrue(settings.exists)
        XCTAssertEqual(settings.elementType, .button)
        XCTAssertEqual(settings.label, "Settings")
        try assertInteractiveElementsAreLabelled(app, screen: "Library (empty)")
    }

    @MainActor
    func testLibraryWithBook() throws {
        let app = WatchUI.launch(seedSampleBook: true)
        let row = WatchUI.libraryRow(in: app)
        // A NavigationLink row: one actionable element whose label reads "title, author, n% read".
        XCTAssertTrue([.button, .cell].contains(row.elementType), "Row type: \(row.elementType.rawValue)")
        XCTAssertTrue(row.label.contains(WatchUI.sampleTitle), "Row label lacks the title: \(row.label)")
        XCTAssertTrue(row.label.contains("Lewis Carroll"), "Row label lacks the author: \(row.label)")
        XCTAssertTrue(row.label.contains("read"), "Row label lacks the progress: \(row.label)")
        try assertInteractiveElementsAreLabelled(app, screen: "Library (one book)")
    }

    /// #156: a book that arrived from the iPhone reads "New, title, author, n% read" until it is opened; back from
    /// the reader the badge is gone. The book row stays one element.
    @MainActor
    func testNewBookBadgeUntilOpened() throws {
        let app = WatchUI.launch(seedSampleBook: true, extraArguments: ["-UITestingNewBook"])
        let row = WatchUI.libraryRow(in: app)
        XCTAssertTrue(row.label.hasPrefix("New"), "Row label should start with \u{201C}New\u{201D}: \(row.label)")
        XCTAssertTrue(row.label.contains(WatchUI.sampleTitle), "Row label lacks the title: \(row.label)")
        XCTAssertTrue(row.label.contains("read"), "Row label lacks the progress: \(row.label)")
        try assertInteractiveElementsAreLabelled(app, screen: "Library (new book)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "watch-library-new-book"
        shot.lifetime = .keepAlways
        add(shot)

        WatchUI.openReader(app)
        let back = WatchUI.element("BackButton", in: app)
        if !WatchUI.waitForHittable(back, timeout: 5) {
            // The bar hid: a tap on the text shows it again.
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()
        }
        XCTAssertTrue(WatchUI.waitForHittable(back, timeout: 5), "The back button should show")
        back.tap()
        XCTAssertTrue(WatchUI.waitForHittable(row, timeout: 10), "Did not return to the Library")
        XCTAssertFalse(row.label.hasPrefix("New"), "The badge should go once the book was opened: \(row.label)")
        XCTAssertTrue(row.label.contains(WatchUI.sampleTitle), "Row label lacks the title: \(row.label)")
    }

    // MARK: Reader

    @MainActor
    func testReaderAndReadingOptions() throws {
        let app = WatchUI.launch(seedSampleBook: true)
        WatchUI.openReader(app)
        let heading = WatchUI.element("readerBlock", in: app)
        XCTAssertTrue(heading.label.contains(WatchUI.sampleChapter), "First block should be the chapter heading: \(heading.label)")
        let options = WatchUI.element("readerOptionsButton", in: app)
        XCTAssertEqual(options.elementType, .button)
        XCTAssertEqual(options.label, "Reading Options")
        try assertInteractiveElementsAreLabelled(app, screen: "Reader")

        WatchUI.openReaderMenu(app)
        assertTextSizeStepper(in: app)
        try assertInteractiveElementsAreLabelled(app, screen: "Reading Options")
        // The chapters are on their own screen (#172), behind a row that reads "Chapters, <current chapter>".
        guard WatchUI.openChapters(app) else { return }
        let chapter = WatchUI.element("chapterButton", in: app)
        XCTAssertTrue(WatchUI.scrollToHittable(chapter, in: app), "Chapter button not reachable")
        XCTAssertTrue(chapter.label.contains(WatchUI.sampleChapter), "Chapter label: \(chapter.label)")
        XCTAssertTrue(chapter.isSelected, "The current chapter must carry the selected trait (the checkmark is hidden)")
        try assertInteractiveElementsAreLabelled(app, screen: "Chapters")
    }

    // MARK: Highlights (#165)

    /// The highlight picker's controls are labelled (the cursor is one adjustable element, "Selected word"), and
    /// the list's row reads the passage and its place in the book.
    @MainActor
    func testHighlightPickerAndList() throws {
        let app = WatchUI.launch(seedSampleBook: true, extraArguments: WatchUI.seededHighlightArguments)
        WatchUI.openReader(app)
        WatchUI.openReaderMenu(app)
        guard WatchUI.openHighlightPicker(app) else { return }
        let cursor = WatchUI.element("highlightCursor", in: app)
        XCTAssertEqual(cursor.label, "Selected word")
        XCTAssertEqual(WatchUI.element("highlightSetStartButton", in: app).label, "Set Start")
        try assertInteractiveElementsAreLabelled(app, screen: "Highlight picker")
        WatchUI.element("highlightCancelButton", in: app).tap()
        XCTAssertTrue(WatchUI.element("readerOptionsButton", in: app).waitForExistence(timeout: 5), "Cancel closes the picker")

        WatchUI.openReaderMenu(app)
        guard WatchUI.openHighlights(app) else { return }
        let row = WatchUI.element("highlightRow", in: app)
        XCTAssertTrue(row.label.contains("Alice was beginning"), "Row label: \(row.label)")
        try assertInteractiveElementsAreLabelled(app, screen: "Highlights")
    }

    @MainActor
    func testHighlightPickerAtAccessibilityXXXL() throws {
        let app = WatchUI.launch(seedSampleBook: true, extraArguments: WatchUI.accessibilityXXXLArguments)
        WatchUI.openReader(app)
        WatchUI.openReaderMenu(app)
        guard WatchUI.openHighlightPicker(app) else { return }
        let setStart = WatchUI.element("highlightSetStartButton", in: app)
        XCTAssertTrue(setStart.isHittable, "Set Start not hittable at AX5")
        XCTAssertTrue(WatchUI.element("highlightNextWordButton", in: app).isHittable, "Next Word not hittable at AX5")
        setStart.tap()
        XCTAssertTrue(WatchUI.element("highlightSaveButton", in: app).waitForExistence(timeout: 5), "Save not shown at AX5")
        XCTAssertTrue(WatchUI.element("highlightSaveButton", in: app).isHittable, "Save not hittable at AX5")
        try assertInteractiveElementsAreLabelled(app, screen: "Highlight picker (AX5)")
    }

    // MARK: Settings

    @MainActor
    func testSettingsAndTypography() throws {
        let app = WatchUI.launch()
        WatchUI.openSettings(app)
        assertTextSizeStepper(in: app)
        try assertInteractiveElementsAreLabelled(app, screen: "Settings")

        WatchUI.openTypography(app)
        let preview = WatchUI.element("typographyPreview", in: app)
        XCTAssertEqual(preview.label, "Text preview")
        try assertInteractiveElementsAreLabelled(app, screen: "Typography")
    }

    /// "Text Size, 16 points": a labelled, adjustable control whose value is spoken in words.
    @MainActor
    private func assertTextSizeStepper(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let stepper = WatchUI.element("textSizeStepper", in: app)
        XCTAssertTrue(stepper.exists, "Text size stepper missing", file: file, line: line)
        XCTAssertEqual(stepper.label, "Text Size", file: file, line: line)
        let value = stepper.value as? String ?? ""
        XCTAssertTrue(value.hasSuffix("points"), "Stepper value should read 'n points', got '\(value)'", file: file, line: line)
    }

    /// Issue #102: the watch Stepper lays its label out between the − and + buttons, where "Tamaño del texto"
    /// broke letter by letter at large sizes. The title now sits above the control; this checks the control
    /// keeps the row's full width and attaches a screenshot of the screen at the largest text size.
    @MainActor
    private func assertStepperSpansRow(_ stepper: XCUIElement, in app: XCUIApplication, screen: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame.width
        XCTAssertGreaterThan(stepper.frame.width, window * 0.7,
                             "\(screen): text size stepper is \(stepper.frame.width) pt wide in a \(window) pt window",
                             file: file, line: line)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "text-size-\(screen)-\(Int(window.rounded()))pt"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Largest accessibility text size (AX5)

    @MainActor
    func testPrimaryControlsAtAccessibilityXXXL_Library() throws {
        let app = WatchUI.launch(extraArguments: WatchUI.accessibilityXXXLArguments)
        XCTAssertTrue(WatchUI.emptyLibraryMessage(in: app).exists)
        XCTAssertTrue(WatchUI.element("settingsButton", in: app).isHittable, "Settings button not hittable at AX5")
        try assertInteractiveElementsAreLabelled(app, screen: "Library (empty, AX5)")
    }

    @MainActor
    func testPrimaryControlsAtAccessibilityXXXL_LibraryWithBook() throws {
        let app = WatchUI.launch(seedSampleBook: true, extraArguments: WatchUI.accessibilityXXXLArguments)
        XCTAssertTrue(WatchUI.libraryRow(in: app).isHittable, "Book row not hittable at AX5")
        XCTAssertTrue(WatchUI.element("settingsButton", in: app).isHittable, "Settings button not hittable at AX5")
        try assertInteractiveElementsAreLabelled(app, screen: "Library (one book, AX5)")
    }

    @MainActor
    func testPrimaryControlsAtAccessibilityXXXL_Reader() throws {
        let app = WatchUI.launch(seedSampleBook: true, extraArguments: WatchUI.accessibilityXXXLArguments)
        WatchUI.openReader(app)
        XCTAssertTrue(WatchUI.element("readerOptionsButton", in: app).isHittable, "Reading Options not hittable at AX5")
        WatchUI.openReaderMenu(app)
        let stepper = WatchUI.element("textSizeStepper", in: app)
        XCTAssertTrue(WatchUI.scrollToHittable(stepper, in: app), "Text size stepper not reachable at AX5")
        assertStepperSpansRow(stepper, in: app, screen: "Reading Options (AX5)")
        // The Chapters row is the menu's last row (#172); the menu grew by the auto-scroll row (#67) and the
        // Highlights section (#165): a few more small drags at this size.
        guard WatchUI.openChapters(app, maxSteps: 20) else { return }
        let chapter = WatchUI.element("chapterButton", in: app)
        XCTAssertTrue(WatchUI.scrollToHittable(chapter, in: app), "Chapter button not reachable at AX5")
        XCTAssertTrue(chapter.isSelected, "The current chapter must carry the selected trait at AX5")
    }

    /// #71: the picture opens at AX5, its viewer's close button is labelled and hittable, and closing returns to
    /// the reader.
    @MainActor
    func testImageViewerAtAccessibilityXXXL() throws {
        let app = WatchUI.launch(seedSampleBook: true,
                                 extraArguments: WatchUI.illustratedBookArguments + WatchUI.accessibilityXXXLArguments)
        WatchUI.openReader(app)
        guard WatchUI.openImageViewer(app) else { return }
        let close = WatchUI.element("imageViewerClose", in: app)
        XCTAssertTrue(close.isHittable, "Image viewer close button not hittable at AX5")
        XCTAssertEqual(close.label, "Close")
        try assertInteractiveElementsAreLabelled(app, screen: "Image viewer (AX5)")
        close.tap()
        XCTAssertTrue(WatchUI.illustration(in: app).waitForExistence(timeout: 5), "Closing did not return to the reader")
    }

    @MainActor
    func testPrimaryControlsAtAccessibilityXXXL_Settings() throws {
        let app = WatchUI.launch(extraArguments: WatchUI.accessibilityXXXLArguments)
        WatchUI.openSettings(app)
        let stepper = WatchUI.element("textSizeStepper", in: app)
        XCTAssertTrue(WatchUI.scrollToHittable(stepper, in: app), "Text size stepper not reachable at AX5")
        try assertInteractiveElementsAreLabelled(app, screen: "Settings (AX5)")
        WatchUI.openTypography(app)
        let typographyStepper = WatchUI.element("textSizeStepper", in: app)
        XCTAssertTrue(WatchUI.scrollToHittable(typographyStepper, in: app), "Typography text size stepper not reachable at AX5")
        assertStepperSpansRow(typographyStepper, in: app, screen: "Typography (AX5)")
    }
}
