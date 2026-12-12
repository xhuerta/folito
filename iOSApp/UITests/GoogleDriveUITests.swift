import XCTest

/// The Google Drive import (#163, docs/GOOGLE_DRIVE.md) without Google: CI has no OAuth client and no Google
/// account, so these tests cover only what can run offline. An unconfigured build (every UI-testing launch without
/// `-UITestingGoogleDrive`) does not offer Google Drive in the Library's + menu. With `-UITestingGoogleDrive` the
/// entry point opens the screen, which lists one picked file in each state; *Choose Books in Google Drive…* behaves
/// as if the browser window was closed (it is never opened), and *Sign Out of Google Drive* asks first and keeps
/// the books. Each screen is attached at the default and the largest accessibility text size; macos.yml exports
/// them as the `google-drive-screenshots` artifact.
final class GoogleDriveUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ arguments: [String], largestText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += arguments
        if largestText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 15), "Library screen did not appear")
        return app
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func openMenu(_ app: XCUIApplication) {
        let menu = app.buttons["libraryAddMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "Add menu missing")
        menu.tap()
        XCTAssertTrue(app.buttons["Import EPUB"].waitForExistence(timeout: 5), "the add menu keeps Import EPUB")
    }

    /// An unconfigured build: + offers Import EPUB and Catalogs, not Google Drive.
    @MainActor
    func testNotOfferedWithoutGoogleClient() {
        let app = launch(["-UITesting"])
        openMenu(app)
        XCTAssertTrue(app.buttons["libraryCatalogs"].exists || app.buttons["Catalogs"].exists, "Catalogs missing")
        XCTAssertFalse(app.buttons["libraryGoogleDrive"].exists, "Google Drive offered without an OAuth client")
        XCTAssertFalse(app.buttons["Google Drive"].exists, "Google Drive offered without an OAuth client")
        screenshot(app, "default-1-menu-unconfigured")
    }

    @MainActor
    func testGoogleDriveScreen() {
        walkThrough(largestText: false)
    }

    @MainActor
    func testGoogleDriveScreenAtLargestTextSize() {
        walkThrough(largestText: true)
    }

    @MainActor
    private func walkThrough(largestText: Bool) {
        let size = largestText ? "ax5" : "default"
        let app = launch(["-UITestingSeedSampleBook", "-UITestingGoogleDrive"], largestText: largestText)
        openMenu(app)
        let item = app.buttons["libraryGoogleDrive"].exists ? app.buttons["libraryGoogleDrive"] : app.buttons["Google Drive"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Google Drive not offered")
        screenshot(app, "\(size)-1-menu")
        item.tap()
        XCTAssertTrue(app.navigationBars["Google Drive"].waitForExistence(timeout: 5), "Google Drive did not open")
        let choose = app.buttons["googleDriveChoose"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5), "Choose Books missing")
        XCTAssertEqual(choose.label, "Choose Books in Google Drive…")
        screenshot(app, "\(size)-2-screen")

        // One row per picked file, read as "name, status".
        let rows = app.descendants(matching: .any).matching(identifier: "googleDriveItem")
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.element(boundBy: 0).label.contains("Pride and Prejudice.epub"))
        XCTAssertTrue(rows.element(boundBy: 0).label.contains("Added to your library"))
        XCTAssertTrue(rows.element(boundBy: 2).label.contains("A newer version is in Google Drive"))
        let update = app.buttons["googleDriveUpdate"]
        RowNavigation.reveal(update, in: app)
        XCTAssertEqual(update.label, "Update “The Time Machine.azw3”")
        screenshot(app, "\(size)-3-rows")

        let signOut = app.buttons["googleDriveSignOut"]
        RowNavigation.reveal(signOut, in: app)
        XCTAssertTrue(app.buttons["googleDriveCheck"].exists, "Check for Updates missing")
        screenshot(app, "\(size)-4-account")

        // Sign out asks first, then forgets the rows; the book stays.
        signOut.tap()
        let confirm = app.sheets.buttons["Sign Out"].exists ? app.sheets.buttons["Sign Out"] : app.buttons["Sign Out"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Sign out not confirmed first")
        screenshot(app, "\(size)-5-sign-out")
        confirm.tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: rows.firstMatch)
        wait(for: [gone], timeout: 5)
        XCTAssertFalse(app.buttons["googleDriveSignOut"].exists)

        // Choosing books: the stub browser window is "closed" at once; no alert, the button is back.
        let again = app.buttons["googleDriveChoose"]
        RowNavigation.reveal(again, in: app)
        again.tap()
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertEqual(app.alerts.count, 0, "closing the browser window is not an error")

        app.buttons["googleDriveDone"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        // At the largest text size the "No Apple Watch" notice fills the first screen and rows below it are not in
        // the accessibility tree until scrolled to (docs/ACCESSIBILITY.md), so the row is revealed first.
        let book = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'libraryRow' AND label CONTAINS 'Alice'")).firstMatch
        RowNavigation.reveal(book, in: app)
        XCTAssertTrue(book.waitForExistence(timeout: 5), "the book stays after signing out")
    }
}
