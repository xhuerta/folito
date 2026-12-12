# Accessibility

Folito aims to behave like Apple's built-in apps: standard SwiftUI components, system text styles and
colours, and the platform conventions described in the
[Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/accessibility).
Each platform has its own section below.

## iOS

### What was done

**Structure (HIG).** Three tabs, each a `NavigationStack`: *Library*, *Reading* and *Settings*. Settings
is an inset-grouped `Form` with *Progress Sync* (pushed screen) and *About* (Privacy Policy, Support,
Version, Acknowledgements with the full licence texts). Toolbar items use standard placements. Empty
states use `ContentUnavailableView`: an empty library ("No Books", with an *Import EPUB* button), no
Apple Watch paired, and Folito not installed on the watch. Once the library has books, the last two are a
compact notice above them (`libraryWatchNotice`: icon and title in `.headline`, the explanation in `.footnote`,
one element, one layout at every size). All icons are SF Symbols. There are no
custom card styles, fonts or colours in the UI chrome.

**VoiceOver.**
- Library rows are a single element (`accessibilityElement(children: .combine)`) that reads
  "title, author, watch state, size", e.g. "Moby-Dick, Herman Melville, On Apple Watch, 1.2 MB". The
  watch state is text with an icon, never colour alone.
- Every swipe and context-menu action on a row (*Send to Apple Watch Again*, *Delete*) is also an
  accessibility action (VoiceOver Actions rotor: swipe up/down on the row).
- Deleting asks for confirmation (`confirmationDialog`, destructive button), so an accidental action from
  the rotor or a full swipe cannot remove a book. The swipe button is tinted red but has no destructive
  role, so the row stays visible until the deletion is confirmed.
- Icon-only toolbar buttons are `Label`s, so VoiceOver reads their title ("Import EPUB"). The spinner
  shown while importing is labelled "Importing book".
- Sliders in *Reading* are read as "title, value" ("Size, 18 pt", "Headings, 125%"). The visual
  title/value row above each slider stays readable too: hiding text that is drawn on screen is what the
  audit reported as "Potentially inaccessible text" (bisected in CI on PR #39).
- The reading preview is one element: "Reading preview, Serif, 18 pt, Sepia".
- Errors use specific alert titles ("Couldn't Import Book", "Couldn't Open File") and a message that says
  what happened and what to do; there is no generic "Error" alert. Sync results appear inline with an icon
  and are announced (`UIAccessibility.post(.announcement)`), as is a finished import; failures are
  prefixed with "Error:" for VoiceOver.
- Section headers come from `Section` and are exposed as headers by the system.
- Links in *About* have the hint "Opens in your web browser."

**Covers and book details.** Library rows (local and Readest) start with the book's cover, the same
`CoverThumbnail` view for both. Covers are decorative (`accessibilityHidden`): the title and author are always next
to them as text, so the row still reads "title, author, …". A book without a cover gets a placeholder drawn as a
bitmap (title and author on a colour picked from the title, white text with at least 6:1 contrast on every
palette colour), so it is artwork, not unscaled text on screen. Covers keep a fixed size at every text size;
nothing switches at `isAccessibilitySize`. Tapping a local row (a `NavigationLink`, so VoiceOver adds "button")
opens the book details; the swipe, context-menu and rotor actions stay on the row. The detail screen is a `List`:
a centred header (cover, title as a header, authors, "Book 2 of Dune"), the description, an *Information* section
of `LabeledContent` rows (publisher, year, language, progress, time remaining, Apple Watch state, ISBN, size) and
the actions. A long description is cut at a word with "…" and a **More** button (with a hint), rather than
line-limited, so no text is clipped at any size. *Delete* uses the increased-contrast system red (system red text
on a white row is about 3.6:1). The navigation bar has no title: a long title was cut there with "…", which the Text clipped audit
flags at AX5 ("Alice’s Adventures in Wonderland", PR #233), and a custom one-line title view instead was flagged as
not supporting Dynamic Type. The header has the whole title as a heading.

**Highlights in the book details (#165).** A *Highlights* section lists the passages highlighted on the Apple Watch,
newest first: each row reads the passage (cut at a word with "…" when long) and "chapter · percentage", wraps at
every text size, and has three labelled buttons, *Copy* (VoiceOver announces "Passage copied"), *Share* and *Delete*
(an icon button labelled "Delete Highlight", which asks "Delete Highlight?" with the message "It’s also deleted on
your Apple Watch." and then announces "Highlight deleted"). Without highlights the section says how to make one
on the watch. `testBookDetailHighlightsAudit` audits it with two seeded highlights (`-UITestingSeedHighlights`) at
the default size and at AX5 (shard `book`).

**Online book details.** *Settings › Book Details* is a standard `Form` section (a `Toggle`, a button with the detail screen's action-row label (`.body`, wraps, 44 pt minimum; a default `Form` button row was flagged "Dynamic Type font sizes are partially unsupported" at AX5), a link
with the "Opens in your web browser." hint, a footer); the bulk lookup's progress row is one element ("Looking up 2
of 8 books…") and its summary is announced. The detail screen's *Find Details Online* opens a sheet built like the
detail screen: cards in a `ScrollView`, never a layout that switches at `isAccessibilitySize`. A single match shows
its cover (decorative), title as a header, authors, year, description and one action row per piece to apply (*Use
This Cover*, *Use Description*, *Use Year, Publisher and Subjects*), each turning into a check-mark label once
applied; several matches are a card of rows (cover, title, authors, year, a chevron), each one element; no matches
and errors use `ContentUnavailableView`. The sheet closes with an icon bar button (✕, labelled *Done*), like the
Library's toolbar: a text bar button keeps a fixed font size and was flagged by the Dynamic Type audit. Values found online carry a footnote "From Open Library" caption in
`secondaryText`. Audited by `testOnlineMatchSheetAudit`; screenshots at default and AX5 sizes in the
`online-metadata-screenshots` artifact (docs/ONLINE_METADATA.md).

**Catalogs (OPDS).** The Library's + is a menu (*Import EPUB*, *Catalogs*; an icon bar button labelled *Add
Books*). *Catalogs* is a sheet with a `NavigationStack`: a `List` of catalogs (title and host, one element; custom
ones have *Remove* as a context-menu and rotor action), an *Add Catalog…* action row and an icon close button
(✕, labelled *Done*). An added catalog with a saved sign-in says *Signed in as …* in its row; *Edit…* (context menu
and rotor action, and an icon *Edit Catalog* bar button on the catalog's own page) opens *Edit Catalog*. Catalog pages hold their rows in a card too; rows are one element (decorative cover, title, authors or a short
summary, and "Not available in a supported format" when the book cannot be downloaded); loading, empty and error states use
`ProgressView` / `ContentUnavailableView`; further pages load from an explicit *Load More* row, not on scroll. A
book's screen is built like the book details (cards in a `ScrollView`, title as a header, *Download* as an action
row with a hint, `DetailRow`s). The add form's fields have visible labels above them instead of placeholders
(placeholder text is a light system gray, below 4.5:1); the address field starts with `https://`. Its errors are
shown inline and announced. Sign-in (#160): the user name and password fields (a `SecureField`, `textContentType`
`.username` / `.password`) also have visible labels above them; the footer says where the password is kept and sent.
A page that answers "sign-in needed" shows the message with *Sign In…* (for an added https catalog) and *Try Again*;
*Sign In…* opens *Edit Catalog* with only the sign-in fields. *Edit Catalog* has the name, the address (one element
labelled *Address* with the address as its value: a URL as the label was flagged "Label not human-readable"; title
in primary `.body` above the value, like `DetailRow`, since a subheadline `secondaryText` title was flagged for contrast
at 6.03:1), the sign-in fields (the saved password is never shown; an empty password keeps it), *Save* (*Sign In* in
the sign-in form) as an icon bar button (a checkmark) so the keyboard never covers it, and *Remove Sign-In* /
*Remove Catalog* as action rows in the high-contrast `destructiveText` colour. Errors are shown inline and announced,
like the add form's. *Edit Catalog* (and so *Sign In*) is cards in a `ScrollView`, not a `Form`: as a `Form`, the
*Password* label row and both sign-in footers were flagged "Dynamic Type font sizes are partially unsupported" at AX5
where they were fully on screen in the middle of the longer edit form (the mid-list artifact below; CI run on
b92d800). *Save* was first a row under the fields: on CI's iPhones it stayed under the keyboard after typing the
password, and a swipe moved neither the `Form` nor the `ScrollView` nor closed the keyboard (runs on b92d800 and
f5967fc), hence the bar button. The notes under the sign-in card are footnote text that wraps, and dragging the
content closes the keyboard (`scrollDismissesKeyboard(.immediately)`). Audited by `testCatalogsListAudit`, `testAddCatalogAudit` and `testAddCatalogLargestTextAudit` (the form's
default and AX5 passes are two tests: together they went past the 300 s allowance), `testCatalogPageAudit`,
`testCatalogBookAudit` (shard `catalogs`), and `testCatalogSignInNeededAudit`, `testCatalogSignInAudit`,
`testEditCatalogAudit` and `testCatalogSearchAudit` (shard `signin`; search results of a catalog that offers
OpenSearch, reached through its search field: a card at the top of the page with a visible label above the field,
as in the catalog forms, since placeholder text is below 4.5:1). The action rows in lists (*Add Catalog…*, *Load More*) are an icon and a text in a plain stack, not a `Label` (a list label's icon column changes at accessibility sizes; *Load More* was flagged "partially unsupported" and "Text clipped" at AX5), and the Catalogs list and catalog pages are cards in a `ScrollView`, not `List`s: as `List`s, the added catalog's row and *Load More* were flagged "partially unsupported" at AX5 wherever they were not on the first screen, even as the last rows (the mid-list artifact below); as cards nothing is flagged and nothing is accepted; screenshots at the default and AX5 sizes in the `catalogs-screenshots`
artifact (`CatalogsUITests`). See docs/OPDS.md. Catalog rows are reached and opened in both `CatalogsUITests` and the audits with
`RowNavigation` (iOSApp/UITests/RowNavigation.swift): at AX5 a row is up to about 380 pt tall, and swiping until
a row was "hittable" was flaky. A slow drag that started on a row became a tap and opened the wrong catalog (CI run
45522603339), and a fling left a row's centre under the navigation bar, so the tap did nothing (job 138876470109).
Drags now start in the left margin, where no row is, move by a computed distance and hold before lifting. The loop
stops once the row's centre is between the bars and above the keyboard, read after the content has stopped moving.
A tap that did not navigate is repeated once, and the tests still assert the destination. The helper reads the clear area once per
call and reuses its last snapshot between drags, because each query costs a round trip. The slower first version
pushed `testCatalogsAtLargestTextSize` past the 180 s per-test allowance. XCTest then restarted the test runner and
xcodebuild failed although every test passed. `CatalogsUITests` now allows 300 s per test.

**Google Drive** (#163, docs/GOOGLE_DRIVE.md). Builds with a Google OAuth client add *Google Drive* to the
Library's + menu (an SF Symbol and a text, like the other items); without one the item is not there. The sheet is
built like the Catalogs list: cards in a `ScrollView` with one layout at every size, an icon close button (✕,
labelled *Done*), the explanation in `.body`, notes in `.footnote` `secondaryText`. *Choose Books in Google Drive…*
is an action row (an icon and a text in a plain stack, 44 pt minimum) with the hint "Opens Google in a browser
window to sign in and choose files."; while it works the row becomes a spinner with a text ("Opening Google
Drive…", "Adding books…", "Checking for updates…"), one element. Each picked file is one element that reads
"file name, status" ("Pride and Prejudice.epub, Added to your library"); the status is text with an icon, never
colour alone, and wraps at every size. A file that changed in Google Drive has an *Update* action row under it,
labelled "Update “file name”" with a hint. *Check for Updates* (with a hint) and *Sign Out of Google Drive* (in the
high-contrast `destructiveText` colour, confirmed by a dialog that says the books stay) are in a *Google Account*
card. Results are announced ("Downloaded “title”.", "Updated “title”.", "All books are up to date.", "Signed out
of Google Drive."). Google's own sign-in and file picker open in the system browser window
(`ASWebAuthenticationSession`) and are Google's pages, not audited here. Audited by `testGoogleDriveAudit` and
`testGoogleDriveLargestTextAudit` (shard `drive`, `-UITestingGoogleDrive`: one row in each state), the two sizes
as two tests so that each stays well inside the 300 s allowance; screenshots at the default and AX5 sizes in the
`google-drive-screenshots` artifact (`GoogleDriveUITests`).

**Library search, sort and browse** (#114). From eight books on, the Library's first row is a search field with a
visible label above it (*Search Library*; placeholder text is below 4.5:1), as on the catalog pages, and a *Clear
Search* button (44 pt) once it holds text; the field has a hint ("Finds books by title, author or series."). It is
not `.searchable`: on iOS 26 the system field, at the bottom of the screen on iPhone, did not survive pushing a
screen from an active search (PR #193), and every result row pushes the book's details; `LibraryBrowseUITests`
opens a book from the results and checks that the navigation bar, the field, the search and the results are still
there when it comes back, at the default and the largest text size. Dragging the list closes the keyboard. A
search that finds nothing shows *No Results* (`ContentUnavailableView`, the description in `secondaryText`; it says
when matching books are hidden by the filter menu). The ↑↓ toolbar menu (an icon bar button labelled *Sort and
Browse*, its value the current choice, e.g. "Title, All Books") holds two titled groups of options, *Sort By* and
*Browse*. *By Author* and *By Series* are `Section`s whose headers (the author or series as written, in
`secondaryText`) the system exposes as headers; the rows are the same rows, with the same actions. Audited by
`testLibrarySearchAudit` / `testLibrarySearchLargestTextAudit`, `testLibraryNoResultsAudit` / `testLibraryNoResultsLargestTextAudit`,
`testLibraryAuthorsAudit` / `testLibraryAuthorsLargestTextAudit` and `testLibrarySeriesAudit` /
`testLibrarySeriesLargestTextAudit` (shard `browse`; the two sizes of a browse mode are two tests, as together they
went past the per-test allowance). At the largest size the compact "No Apple Watch" notice under the field
fills the first screen and the results start below it (rows below the screen are not in the accessibility tree), so
the search passes scroll to the results and audit from the end of the list, and the browse passes audit the top of
the list and then its end, like the one-book audit (see "Rows in the middle of a long list at AX5"). The open menu itself is a system menu and is not audited.

**Collections** (#164). *By Collection* is a section per collection, its header the collection's name (a header,
like the author and series headers), then *Not in a Collection*. Above them, *Manage Collections* and *Add Books to
a Collection* are rows of their own (an icon and a text, one layout at every size, not a `Label`); with no
collection yet the section explains collections and offers *New Collection*. Every book row, local or only in
Readest, has *Add to Collection…* in its context menu and as a VoiceOver action, and one *Remove from “name”*
action per collection it is in (the context menu groups them under *Remove from Collection*). The book details have
a *Collections* card: each collection with a 44 pt remove button labelled *Remove from “name”*, then *Add to
Collection…*. In the collection picker each collection is a button with the selected trait when the book is in it
(hint "Adds to this collection." / "Removes from this collection."), the check mark is not colour only. The
Collections screen's rows rename on a tap (hint "Renames the collection.") and have *Rename*, *Move Up*, *Move Down*
and *Delete* actions, so reordering does not need a drag; deleting asks first and says the books are kept. The name
form's field has a visible label above it (*Collection Name*), not a placeholder, and a name already in use is
explained under the field and announced. *Add Books to a Collection* is a list of its own in selection mode (the
Library's grouped modes list a book in several sections). The Collections sheet closes with an icon bar button (✕, labelled *Done*), like the Catalogs sheet, and has a
large title: its list is short and does not scroll, so under an inline bar its first header stayed within the bar's
scroll edge margin on every page and was never audited clear of it. Audited by `testLibraryCollectionsAudit` /
`testLibraryCollectionsLargestTextAudit` and `testManageCollectionsAudit` / `testManageCollectionsLargestTextAudit`
(shard `browse`, `-UITestingSeedCollections`).

**Dynamic Type.** No fixed point sizes in UI chrome; only text styles. Layouts that would truncate switch
at accessibility sizes: the size/state line of library rows stacks vertically (`AnyLayout`), slider
title/value rows use `ViewThatFits`, and the preset grid's minimum column width is a `@ScaledMetric`, so it
goes to one column as the text grows. *Font* and *Alignment* in Reading are rows like Settings' rows (title
and current value in a `LabeledContent`, stacked at accessibility sizes) that push a list of the options, at
every text size; they are not segmented controls (see "Automated audit" for why). Multiline
text is never line-limited. The reading preview is content: it intentionally uses the reader's own font
size (the one sent to the watch) and keeps a fixed watch-like width.

**Colour and contrast.** UI chrome uses system colours (`.primary`, `.green`, `.orange`, `.red`, `.tint`),
the AccentColor and one app colour for all secondary text, `secondaryText` (`iOSApp/Views/SecondaryText.swift`).
The system's `secondaryLabel` is a 60% gray: the CI audit measured #8A8A8E on white (3.44:1) and #85858B on the
grouped background (3.29:1), below WCAG AA's 4.5:1 for text at footnote/subheadline sizes. So every piece of
secondary text uses `secondaryText` instead: the text the app styles itself (author line, file size and watch
state in library rows, slider values, the sync explanations, the watch connection note) and also the text a
system component would draw in `secondaryLabel` (section headers and footers, `LabeledContent` values such as
"On"/"Off", the version and licence names, `ContentUnavailableView` descriptions such as "No Books"), which the
app colours explicitly. `secondaryText` is made of opaque system grays, #636366 in light mode (5.3:1 on the
grouped background, 6.0:1 on white) and #AEAEB2 in dark mode (at least 6:1 on every dark background),
#48484A / #D1D1D6 with Increase Contrast. `SecondaryTextContrastTests` checks ≥ 4.5:1 against every system
background in light/dark, normal/increased contrast, base/elevated. The only hard-coded colours besides
these are the reader themes in the preview (shared with the watch). Coloured status labels colour only the
symbol; the text stays primary or `secondaryText`, because coloured text such as system green on white falls
below 4.5:1. Increase Contrast, Reduce Transparency, Bold Text, Smart Invert and Dark Mode are handled by the
system components; nothing overrides them. There are no custom animations, so Reduce Motion needs no special
handling (any future custom animation must check `accessibilityReduceMotion`).

**Localizability.** Every user-facing string is a `LocalizedStringKey` literal or goes through
`String(localized:comment:)`; values are formatted with `FormatStyle` (`.percent`, `.number`,
`.byteCount`). ReaderCore's English-only option titles are not shown; the iPhone uses
`ReadingSettingsText` instead. Translations come next.

### Automated audit

`FolitoUITests` (`iOSApp/UITests/AccessibilityAuditTests.swift`) launches the app and calls
`XCUIApplication.performAccessibilityAudit` on: the empty library, a library with one book, Settings,
Progress Sync, Acknowledgements, Reading and the book detail screen (`-UITestingSeedCovers`: a book with a cover,
a series and a long description; its *Highlights* section with `-UITestingSeedHighlights`), Settings' *Book Details* section alone (`-UITestingSettingsBookDetailsOnly`),
and the Catalogs screens with fixed feeds and no network (`-UITestingMockCatalogs`): the Catalogs list, Add Catalog,
a catalog page, a catalog book, a page that needs a sign-in, the Sign In form and Edit Catalog.

**When it runs.** The audit drives the simulator screen by screen and its 20 tests take about 30 minutes on CI
(run as seven parallel shards of `AccessibilityAuditTests`: `library`, `book`, `catalogs`, `signin`, `browse`, `drive` and `rest`), so it is not
part of the PR-blocking macOS workflow and not a required check. It has its own workflow,
`.github/workflows/accessibility.yml` ("Accessibility audit"), which runs:
- every night on `main` (not on every push);
- manually: GitHub › Actions › *Accessibility audit* › *Run workflow* (choose the branch);
- on a pull request that has the label `accessibility` (when the label is added, and on every later push
  while it is set). Add the label to PRs that may affect VoiceOver, contrast or text sizes.

Each test has a time limit (`-test-timeouts-enabled YES`, 180 s by default, 300 s at most) and the audit
step stops after 35 minutes (the job after 40), so a hung simulator fails the run instead of stalling it. Each shard always prints the
findings and uploads `ios-accessibility-xcresult-<shard>`. The fast, deterministic accessibility checks (for example
`SecondaryTextContrastTests` and the reader palette contrast tests in ReaderCore) are unit tests and still run
on every PR.

Launch arguments (handled only in Debug builds, see `iOSApp/Support/UITestingSupport.swift`):
- `-UITesting`: the library uses a fresh temporary directory (starts empty; the real library is untouched).
- `-UITestingSeedSampleBook`: the same, plus one tiny built-in public-domain sample book.

Run locally:

```sh
xcodegen generate
xcodebuild test -project Folito.xcodeproj -scheme Folito \
  -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:FolitoUITests
```

#### Accepted audit findings

| Element | Audit type | Why it is accepted |
|---|---|---|
| Reading preview (`typographyPreview`) | Dynamic Type, Contrast, Text clipped | It is content, not chrome: it renders the book text exactly as the watch will, at the reader's chosen point size and theme colours (for example the *Dim* theme). Scaling it with Dynamic Type would make the preview wrong. Its accessibility value describes the settings in words. |
| No element, on the `Form` screens with section footers (*Settings*, *Settings* › *Book Details*, *Acknowledgements*, *Add Catalog*, *Edit Catalog*, catalog *Sign In*) at AX5 only | Dynamic Type ("Dynamic Type font sizes are unsupported" / "partially unsupported"), Text clipped ("Text clipped") | Caused by the system's `Form` / `List` section footers (see below). The footer texts are standard `Text` in a section footer; they do scale (a footer grows to 267 pt tall at AX5) and nothing is cut off on screen. Accepted only with no element, those exact descriptions, those screens and the largest-size pass (`formFooterFindingsAtLargestText`; the catalog forms use the same rule as *Add Catalog* did since #159, unchanged). |

How the footer finding was found (PR #39, CI runs on commits 15ef124 and 1ae099f): temporary launch switches
removed one suspect at a time and the AX5 audit was repeated for each. Removing only the section footer texts
removed every element-less finding on Acknowledgements (3 to 0) and all but one on Settings (9 to 1);
removing the headers only, using the default soft scroll edge, hiding the tab bar or the title, dropping the
`LabeledContent` values, replacing the `NavigationLink` rows, or `.fixedSize` on the footers did not remove
them (hiding the tab bar or using an inline title only changes which page they appear on). The last Settings
finding ("partially unsupported", no element) is not attributed; it is covered by the same acceptance.

**Layouts that switch at a fixed text size.** The Dynamic Type and Text clipped audits change the text size
themselves while they check a screen, even when the app was launched at AX5: frames measured right before an
audit and in its findings differed by 50–200 pt on Reading (PR #40, CI run on ad6274e, rows held mid-screen
with `-AXProbe` variants). A view that picks a different layout at `isAccessibilitySize` is replaced under the
audit. On Reading, *Font* was a segmented control at normal sizes and a pushed-list row at accessibility
sizes, and the audit reported "Text clipped" and "Dynamic Type font sizes are partially unsupported" on its
title and value (*Font*, *System*) at AX5: the four font segments truncate *System* at the larger sizes.
Whether it was reported depended on where a page boundary left the row (main passed on ba11a3e, the PR runs
failed). *Alignment* (two short segments) was never flagged; the preset buttons, whose grid also switched at
`isAccessibilitySize`, were flagged once. The fix is a layout that works at every size (one row at every
size; a scaled grid column width), not an acceptance. Prefer `ViewThatFits` or scaled metrics to a switch on
`isAccessibilitySize`. The Library's book rows hit the same audit once the Readest library put more rows under
the first book (PR #43): the watch state and size line switched from an `HStack` to a `VStack` and the whole
first row was flagged. It now uses a wrapping layout at every size, and cloud-only rows show their cover at
every size.

**Rows in the middle of a long list at AX5.** The Readest library audits still flagged the first, local row
(title, author, "Waiting for Apple Watch", size: "Dynamic Type font sizes are partially unsupported", and
"Text clipped" on the watch state) after the wrapping layout (PR #45). At AX5 the "No Apple Watch" card fills
the first screen, so that row is fully on screen only at a scroll offset of about 500 pt, with the three
Readest-only rows still below it; the audits re-render the screen at smaller sizes at that offset, where the
row has moved off the screen. Logged row frames per page (CI run on 92d96bf) showed it is flagged only on that
page, not where it is partly off screen and not in the one-book library, where it is the last row and the list
cannot stay scrolled. Simulating a paired watch (a small status row instead of the card) did not help: the
row's watch state was then flagged at the next mid-list page. Not a layout problem, and not accepted: the
Readest audits start their largest-size pass below the local row (`openCloudRowsAtLargestText`), and
`testLibraryReadestLocalRowAudit` audits that row, Readest icon included, with the library filtered to *On
This iPhone*, where it is the last row as in the one-book audit.

The compact watch notice (issue #63) is shorter than the card was, which brought the same artifact back to
the one-book audits: at AX5 the book row was fully on screen on a page in the middle of the list and its watch
state was flagged "Text clipped". The notice itself was first a `Label` with the texts in its title; in a list a
label's icon column changes at accessibility sizes, and both its texts were flagged on the first page. It is
now a plain stack (icon beside the title, the text under both at full width). Not accepted: the largest-size
pass of `testLibraryWithBookAudit` and `testLibraryReadestLocalRowAudit` audits the top of the list and then
the end (`openWatchNoticeAtTop`, `scrollToLastRow`), where the book is the last row. At the default size the
Readest library is only a little taller than the screen, so once scrolled to the Readest rows it cannot
scroll on and the notice stayed within 16 pt of the navigation bar ("never audited clear of the bars"); the
default pass of the Readest audits starts back at the top (`openCloudRowsAtTop`). There the notice is the first
row, right below the expanded large title, but still within 16 pt of the navigation bar's frame, so it still
never counted as audited clear (CI on 240711f, `testLibraryReadestOfflineAudit`: bar bottom 168 pt at the top,
the notice under the collapsed bar at 90 pt once scrolled). Not a layout bug: at rest at the top nothing is
scrolled under the bar, so there is no scroll edge effect and the notice is fully visible, as on a device. While
the bar shows its expanded large title, the harness counts texts as clear from the bar's bottom edge, without
the 16 pt margin (`textsClearOfBars`); the margin still applies once anything is scrolled under the bar.

In the Book detail audit, the file size row ("327 bytes") ended 2.7 pt inside the 16 pt margin above the tab bar
and was flagged for contrast, although a screenshot measured 5.64:1 (PR #124). The tab bar's scroll edge effect
reaches further than the navigation bar's. So a contrast finding within 32 pt of the tab bar is treated as under
a bar (`nearTabBar`). The text still has to pass the audit clear of the bars, with the usual 16 pt margin, on
another page.

Below a collapsed (inline) navigation bar the effect also reaches past 16 pt. *Edit Catalog*'s content at the
default size is a few points taller than CI's iPhone screen, so after the audit's drag it rests about 12 pt up,
with the first card's top edge under the bar (screen recording and failure screenshot of CI run 45508887501). Its
first label, *Name*, 17 pt below the bar's bottom edge, was flagged for contrast at 21.00:1 measured from the
screenshot (black on the white card; 5.99:1 with `secondaryText`, the same artefact), while it passed at rest on the
first page. So a contrast finding within 40 pt below a collapsed navigation bar is also treated as under a bar (the label's top
was 33 pt below the bar's frame, 126 to 159 pt, so the tab bar's 32 pt missed it by 1 pt in run 45516248728)
(`nearNavigationBar`); not with the expanded large title, where nothing is scrolled under the bar. As above, the
same text must still pass the audit clear of the bars, with the usual 16 pt margin, on another page.

**Settings › Book Details at AX5** (PR #47) hit the same artifact. The AX5 Settings audit flagged *Look Up
Missing Details Now* (`onlineBulkStart`): "Dynamic Type font sizes are partially unsupported", on one page
only, where the button was fully on screen in the middle of the list; the toggle above it and the link below
it, fully on screen on the same page, were not flagged (CI run on c849128). Its label is a wrapping `.body`
text with a 44 pt minimum height, the same rules as the detail screen's action buttons, which pass. Not
accepted: the Settings pass at AX5 scrolls on, on the pages where the button is fully on screen, until it is
above the screen (`skipBookDetailsRows`), and `testSettingsBookDetailsAudit` audits the section alone
(`-UITestingSettingsBookDetailsOnly`, a UI-testing switch that shows only that section in the same `Form`),
where its rows are on the first screen at scroll offset 0, which does not move when the audit changes the
text size.
The same finding came back on main (CI on 240711f, `testSettingsAudit`): the drag of a page leaves the list
decelerating after XCTest's idle wait, so `skipBookDetailsRows` read the button's frame while it was still
moving, saw it not yet fully on screen and did not skip, and the audit a moment later found it fully on screen
at 351–568 pt. The button itself was unchanged (`ActionLabel`: `.body`, wraps, no line limit or scale factor,
44 pt minimum). Each scroll of the audit pages now waits until the texts on screen stop moving
(`waitForScrollToSettle`), and the skip checks the button against the whole screen, not only the area clear
of the bars.
That did not help (CI on PR #124): the log shows the list had settled and `skipBookDetailsRows` read the
button's frame, found its top on screen but its bottom below the screen, and returned without scrolling; the
Dynamic Type audit four seconds later reported it fully on screen at 349–567 pt. Nothing moved in between: the
audit re-renders the screen at smaller sizes at the same scroll offset, the rows above the button get shorter
and the button moves up into full view (the same effect as the fixed-size layout switches above). The button
is unchanged and passes at scroll offset 0 in `testSettingsBookDetailsAudit`, so this is not an app bug and
not accepted: the skip now starts as soon as any part of the button is on screen at AX5, and scrolls on until
it is above the area clear of the bars. Each skip is logged with the button's frame.

**The book detail screen** (PR #46) was first a `List`: an inset-grouped section per part, `LabeledContent`
rows for the publication details, action rows and a separate *More* row under the description. At AX5 the
audit reported "Dynamic Type font sizes are unsupported" and "Text clipped" with no element on the pages
showing the section headers, the details and the actions, and "partially unsupported" on *More* (CI run on
62f6984). It is now a `ScrollView` of cards with one layout at every size: section titles in `.headline`,
each detail as title above value (one element), action buttons whose labels use `.body`, wrap and keep a
44 pt minimum height, and *More* as a borderless button under the text with the same rules. No finding is
accepted for this screen.

Every finding (accepted or not) is printed in the CI log ("Accessibility audit issue (accepted|FAILS)") with
its element, frame, the audit's detailed description and, for contrast findings, the contrast measured from
a screenshot of the element; findings that fail also attach a screenshot to the result bundle.

The audit runs one audit type at a time (all the types `.all` covers), because a single `.all` audit of a
screen can exceed XCTest's internal time limit on slower CI simulators; a timed-out type is run again, up to
three attempts (a timeout is not a finding).

Anything else the audit reports fails the test. If a new finding must be accepted, add it to
`isAccepted(_:)` *and* to this table with the reason.

### Testing manually

**VoiceOver** (Settings › Accessibility › VoiceOver, or triple-click the side button if the shortcut is set):
1. Library: swipe through; each book must be one element with title, author, state and size. On a book,
   swipe up/down: *Send to Apple Watch Again* (only when the watch can receive it) and *Delete*. Choose
   *Delete* and check the confirmation is read and *Cancel* keeps the book.
2. Import an EPUB: "Imported “title”." is announced. Import a non-EPUB renamed to `.epub`: the alert reads
   "Couldn't Import Book" and the reason.
3. Reading: each slider reads its title and value; swipe up/down changes it by one step.
4. Settings › Progress Sync: Test Connection with a wrong password; the result is announced and starts
   with "Error".

**Dynamic Type** (Settings › Accessibility › Display & Text Size › Larger Text, enable *Larger
Accessibility Sizes*, drag to the maximum; or Xcode's Environment Overrides): every screen must scroll
without clipped or overlapping text; the Font/Alignment rows stack their value under the title; library rows stack.

**Contrast and appearance:** turn on Increase Contrast, Reduce Transparency, Bold Text, Smart Invert and
Dark Mode one at a time and check every screen remains legible (the reading preview keeps its theme colours
by design).

**Accessibility Inspector** (Xcode › Open Developer Tool › Accessibility Inspector): target the simulator,
use *Audit* › *Run Audit* on each screen, and the inspection pointer to check labels, values and traits.

### Known gaps

- Reading progress is not shown in library rows. The watch now reports it (`progress` in the library report) and
  the book detail screen shows it; adding it to the row text, formatted with `.percent`, is left for later.
- The audit only checks what is on screen; alerts, the delete confirmation, the file importer and the
  context menu are checked manually.
- Licence texts are shown as provided (English, hard-wrapped at about 80 columns), so at the largest
  sizes the wrapping is uneven, but nothing is clipped.
- Open findings of the iOS audit, tracked for a follow-up; the audit job is non-blocking. (The Settings
  "Support" and "Acknowledgements" rows now drop their icon at accessibility sizes, and the welcome tour moves
  its page counter and Skip button from the navigation bar into the scrolling page there, which fixed their
  AX5 findings.)
  - Findings without an element: "Potentially inaccessible text" on Reading was the slider title/value rows,
    hidden from accessibility (fixed: they are no longer hidden). Dynamic Type and Text clipped on Settings and
    Acknowledgements at AX5 come from the system's section footers and are accepted narrowly (see "Accepted
    audit findings"); the hard scroll edges were ruled out.

## Apple Watch

### What was done

**Structure (HIG).** One `NavigationStack`: *Library* → reader, with *Settings* behind a gear in the
`.topBarTrailing` toolbar placement and the reader's options (*Reading Options*: text size, typography,
dictionary, chapters) behind a `.topBarTrailing` button. Lists, pickers, steppers and toggles are standard
SwiftUI controls with system styles; there is no custom chrome. The empty library is a
`ContentUnavailableView` ("No Books"). Deleting a book (swipe, VoiceOver action, or the "can't open" screen),
Settings › Reset, Remove Credentials and Typography › Reset to Defaults all use `role: .destructive`
behind a `confirmationDialog`.

**VoiceOver.**
- Library rows are one element: "title, author, 43% read". *Delete* is also an accessibility action
  (Actions rotor), and it asks for confirmation like the swipe does.
- A book that arrived from the iPhone and has not been opened on the watch yet (#156) shows a *New* badge
  above its title until the reader first opens it; the row then reads "New, title, author, 0% read" (first,
  like Mail's "Unread"). The badge is the word in `.caption2` semibold (scales with Dynamic Type), black on the
  accent colour (about 8:1, `NewBadgeContrastTests`), so it never relies on colour. The state is stored in the
  library index (`LibraryEntry.unopened`); books already on the watch before the badge existed decode as opened,
  and a book sent again keeps its state.
- With *Settings › Show Covers* on (the default), each row starts with a small
  cover (30 × 45 pt, decorative and hidden from VoiceOver, so the row still reads "title, author, 43% read").
  The cover keeps its size at every text size and the text wraps beside it; a cover-less book gets a tile in
  the colour the iPhone uses for its placeholder. Turning the setting off restores the text-only row exactly.
- Icon-only buttons are `Label`s ("Settings", "Reading Options", "Previous Word", "Next Word"); decorative
  icons (error glyphs, the current-chapter checkmark, list bullets) are hidden, and the current chapter in
  the chapter list has the *Selected* trait instead.
- Chapters (*Options › Chapters*, #172): one row that reads "Chapters, <current chapter>" with the hint
  "Lists the book's chapters."; it pushes the chapter list, which opens scrolled to the current chapter.
- Bookmarks (*Options › Bookmarks*): *Add Bookmark* has a hint ("Bookmarks the line at the top of the
  screen."), VoiceOver announces "Bookmark added" and the button then reads *Bookmarked*, dimmed. Each row of
  *All Bookmarks* is one button (chapter, first words, percentage) with the hint "Opens the book at this
  bookmark." and the action *Delete Bookmark* next to swipe to delete; all of it wraps at large text sizes.
- Highlights (*Options › Highlights*, #165): *Highlight…* has the hint "Chooses a passage word by word with the
  Digital Crown." and opens the word picker (titled *Start*, then *End*). Its cursor is one adjustable element
  ("Selected word") whose value is the word and its position ("Alice, word 1 of 12"), then the word and the size
  of the selection ("tired, 4 words selected"); swipe up / down moves it, like the word lookup cursor. *Set Start*
  and *Save* have hints, VoiceOver announces "Start set. Now choose the last word.", then "Highlight saved" (or
  "Already highlighted"), with haptics. The selection is tinted and underlined (not colour alone); the cursor
  word is black on yellow and bold. Each paragraph of the reader has the VoiceOver actions *Highlight This
  Paragraph* and *Highlight to End of Paragraph* (from the word at the reading line when the paragraph holds
  it), and, once highlighted, *Remove Highlight*; a highlighted paragraph has the value "Highlighted" or "Partly
  highlighted". Each row of *All Highlights* is one button (passage, chapter, percentage) with the hint "Opens
  the book at this highlight." and the action *Delete Highlight* next to swipe to delete; the empty list says
  "No highlights in this book.".
- Auto-scroll (*Options › Auto-Scroll*, #67): never starts by itself. *Start Auto-Scroll* has the value
  "Speed 3 of 7" and a hint. While it runs, the text is covered by one element, "Auto-Scroll, Speed 3 of 7",
  adjustable with swipe up / down (the speed), whose double-tap pauses; while paused, the badge (shown as
  "Paused – Tap to Continue", read as "Auto-Scroll Paused", hint "Tap the text to resume.") is readable and a double-tap on any paragraph resumes. VoiceOver
  announces "End of book. Auto-scroll stopped." at the end. The speed is in lines per minute, so it reads
  the same at every text size.
- Reader: every block (paragraph, heading, quote, list item) is one element; headings carry `.isHeader`
  and their level (`accessibilityHeading(.h1…)`), so the rotor's *Headings* jumps between chapter titles.
  Every block also has the action *Look Up a Word*, even with *Tap Paragraph to Look Up* turned off.
- Pictures in the text (#71): each picture is one element that reads its `alt` text with the *Image* trait, or
  just "Image" when the book gives none, with the hint "Opens the image full screen."; the default action
  (double-tap) opens it. It has no *Look Up a Word* action. A picture that cannot be shown (SVG, a damaged file,
  over the transfer cap) is drawn as its description in a frame, in the reader's body font, so it follows the
  reader's text size. The small "opens" badge on a picture is decorative and hidden.
- Picture viewer: the picture full screen on black, one element with the same label, value "150%" (the zoom)
  and the hint "Swipe up or down to zoom." (adjustable: swipe up / down zooms in 50 % steps, so it works
  without the Digital Crown). The Digital Crown zooms from 1x to 3x with detents, a drag pans, a double tap
  switches between fit and 2.5x (animated, at once with Reduce Motion). The close button (top left) is
  labelled *Close*, at least 40 × 40 pt, its symbol in `.body` so it grows with Dynamic Type; the two-finger
  scrub closes too. Closing returns to the same line: the reader is not scrolled underneath.
- The sync status glyph sits on the *Reading Options* button (never in the back button's slot); the button's
  VoiceOver value is the status ("Syncing reading progress", "Offline. Progress will sync when you're
  connected.", "Sync failed. Check the server in Settings."), and *Reading Options* opens with a note that
  says what failed (offline, account not accepted, server error). Nothing is shown while idle.
- The reader's top bar hides while scrolling down through the text and returns when scrolling up a little or
  on a tap on the text (that tap does not open the word lookup). With VoiceOver on it never hides. The time
  is drawn by watchOS, which documents no API for an app to hide it; the hidden-bar screenshot of
  `WatchReaderTopBarTests` shows what stays on screen.
- Word lookup: the word cursor is one *adjustable* element, "Selected word, *truth*, word 4 of 23". Swipe
  up/down moves to the next/previous word, so it works without the Digital Crown. Turning the crown
  still moves it (with the crown's own detent haptics); the buttons and VoiceOver play a click.
- Progress (top of *Reading Options*, always shown): "38% read", footnote text that VoiceOver reads as it is
  ("38 percent read"), its own element above the time remaining. Same wording and number as the Library row.
- Time remaining (top of *Reading Options*, *Settings › Show Time Remaining*): the visible line is
  abbreviated ("12 min left in chapter · 3 hr, 20 min in book"), VoiceOver reads full sentences ("12 minutes
  left in chapter. 3 hours, 20 minutes left in book."). It is footnote text, so it follows Dynamic Type and
  wraps instead of truncating; it is not over the page, so the reading view keeps all its space. The iPhone
  library row reads "3 hours, 20 minutes left" the same way.
- Steppers read as "Text Size, 16 points", "Letter Spacing, +0.25 points", etc.
- Definitions: the entry word is a header; each sense (number, definition, examples) is one element.

**Dynamic Type.** UI chrome uses text styles only (`.headline`, `.footnote`, `.caption2`, `.title3`) and
scales. Library titles and authors allow more lines at accessibility sizes; the word picker, error screens
and the empty library scroll instead of clipping. The **reader body** keeps the user's chosen point size by
default (it is content, and the size is synced with the iPhone). *Typography › Match System Text Size*
(`ReaderTypography.matchSystemTextSize`, model version 2) scales that size with the watch's Text Size
setting (via `@ScaledMetric(relativeTo: .body)`), clamped to 10–40 pt; headings scale with it.

**Colour and contrast.** Reader theme colours live in ReaderCore (`ThemePalette`), and
`ReaderAccessibilityTests` checks WCAG 2 contrast for every theme: body text ≥ 7:1, secondary text
(quotes) and accent (links / glyphs over the page) ≥ 4.5:1. No theme was below 4.5:1 for body text;
the accent used to be the app tint everywhere, which on the sepia page would have been about 2.2:1, so
each theme now has its own accent.

| Theme | Body | Secondary | Accent | With Increase Contrast (body / secondary / accent) |
|---|---|---|---|---|
| Dark | 21.0 | 14.8 | 8.2 | 21.0 / 21.0 / 11.8 |
| Dim | 10.6 | 7.5 | 7.1 | 15.9 / 13.1 / 11.8 |
| Sepia | 11.6 | 7.5 | 7.1 | 15.6 / 11.6 / 10.3 |
| High Contrast | 21.0 | 21.0 | 11.8 | 21.0 / 21.0 / 11.8 |
| Always On (any theme) | 8.6 | 6.2 | 7.5 | (same) |

Highlighted text (#165) sits on a subtle background per theme (`ThemePalette.highlight`); `HighlightTests`
checks body text over it ≥ 4.5:1, quotes and accent ≥ 4.5:1 (quotes ≥ 3:1 in Always On), and the tint
against the page ≥ 1.4:1 so the highlight stays visible:

| Theme | Body text on highlight | Highlight vs page | With Increase Contrast (text / page) |
|---|---|---|---|
| Dark | 12.3 | 1.7 | 9.8 / 2.15 |
| Dim | 7.1 | 1.49 | 7.4 / 2.15 |
| Sepia | 8.3 | 1.41 | 10.6 / 1.48 |
| High Contrast | 9.8 | 2.15 | (same) |
| Always On (any theme) | 6.1 | 1.41 | (same) |

- **Increase Contrast** (`colorSchemeContrast == .increased`) switches the reader to the theme's
  high-contrast variant (same background, stronger text).
- **Bold Text** (`legibilityWeight == .bold`) makes the reader's body text semibold (headings stay bold).
- The highlighted word in the word picker is black on yellow (about 15:1 with the system yellow) and bold, so it does not rely on
  colour alone. The sync error glyph differs in shape, not only in colour.

**Always On.** While `isLuminanceReduced` (wrist down), the reader uses a dim palette on black (also for
sepia, so the page doesn't light up the screen) and hides the sync glyph. Changing colours does not move
the reading position (`ReaderRenderStyle.layoutKey`).

**Motion.** There are no custom animations. Jumps (restoring the position, chapters, the other device's
position) scroll without animation, so Reduce Motion needs nothing extra. Auto-scroll moves the text
continuously by design, so with Reduce Motion it is still offered but starts no faster than the default
speed (`AutoScroll.reduceMotionMaxLevel`; the user can turn it up), and its speed badge appears and goes
without fading.

**Digital Crown.** The reader is a plain `ScrollView`, so the crown scrolls it with the system's
momentum and detents, like other system apps. In the word picker the crown moves the word cursor
(`digitalCrownRotation`, detent haptics); the page can still be scrolled by touch. A tap on the text
opens the picker on the word under the finger (estimated from the tap position, usually exact or one word
off); the VoiceOver *Look Up a Word* action starts at the first word. The picker's previous / next
buttons are 40 pt circles (scaled with Dynamic Type) on one row with *Look Up*; at large text sizes the
row stacks.

**Haptics.** `WKInterfaceDevice.play`: `.click` when the word cursor moves by a button or VoiceOver,
`.success` / `.failure` when a lookup succeeds or fails.

**Errors.** Messages say what happened and what to do (`WatchMessages`, unit-tested), for example "Can't
reach the server. Check that your watch or iPhone is online, then try again." or "This book's file is
damaged. Delete it here and send it again from Folito on your iPhone." There is no bare "Error".

**Localizability.** Literal strings in `Text`/`Button`/`Label` are localizable keys; other strings use
`String(localized:comment:)`; sentences with values are single format strings ("%@ read"), never
concatenated; percentages and numbers use `FormatStyle` (`ReadingProgressFormat`, rounded down so an
unfinished book never shows 100%). ReaderCore's English option titles are not shown on the watch
(`localizedName` in `WatchApp/Logic/WatchStrings.swift`).

**Complications and Smart Stack** (`WidgetShared/ComplicationViews.swift`, `WatchWidgets/`). Each family is
one VoiceOver element: "Folito, 45% of Pride and Prejudice" (VoiceOver says "45 percent"); the rectangular
family adds the chapter as its value; with no book in progress it reads "Folito, start reading". System fonts
and SF Symbols only (`book.fill`, `book.closed`), so the system sizes them per watch and face. On a tinted
face only the gauge and the symbol are `widgetAccentable`; the text stays white. Title and chapter are
`privacySensitive`: on a locked watch (and in the VoiceOver label) only the percentage remains. With the wrist
down (Always On) the accent colour is dimmed. All strings are localized in the 8 languages, in both the watch
app's and the extension's catalogs.

### Tests

- ReaderCore (`swift test`, also on Linux): `ReaderAccessibilityTests`: contrast of every palette,
  palette selection, Bold Text / Dynamic Type in `spec(for:accessibility:)`, migration of version-1
  typography JSON, tolerant decoding and the wire format of `matchSystemTextSize`.
- Watch (`WatchApp/Tests/InlineImageTests.swift`, #71): the viewer's zoom steps and clamping, which pictures stay
  decoded, the reader's actions on image blocks.
- Watch (`WatchApp/Tests/AccessibilityTests.swift`): percent formatting, error-message mapping, the
  adjustable word cursor and its haptics (spy), accessibility-aware render styles and the style cache.
- Watch (`WatchApp/Tests/HighlightReaderTests.swift`, #165): saving from the picker and with the VoiceOver
  paragraph actions, "Highlighted" / "Partly highlighted" coverage, the picker's cursor value and haptics.
- Watch UI tests (`FolitoWatchUITests`, `WatchApp/UITests/`): see *Automated checks* below.
- Complications (`WatchApp/Tests/ComplicationTests.swift`): VoiceOver labels (with and without redaction),
  inline text shortening; `ComplicationSnapshotTests` renders default, tinted, redacted and Always On images of
  every family (CI artifact `complication-screenshots`) for visual review.

### Automated checks

`XCUIApplication.performAccessibilityAudit(for:_:)` is available on watchOS 10+ (Apple's documentation
lists iOS 17, macOS 14, tvOS 17, visionOS 1 and **watchOS 10**; the `.dynamicType`, `.textClipped` and
`.trait` audit types exist on watchOS but not on macOS). The watch UI-test target uses it and adds explicit
checks the audit does not make:

- `WatchAccessibilityAuditTests`: the audit on the empty library, the library with one book (also with a *New* book), the reader,
  *Reading Options*, its chapter list, Settings and Typography, and, on the illustrated seed (`-UITestingSeedIllustratedBook`, #71), the reader with a picture
  and the picture viewer, at the default size and at AX5. Like on iOS it runs the types `.all` covers one at a time
  (a timed-out type is retried once) and prints every finding with its element in the CI log.
- `WatchReaderTopBarTests`: the reader's top bar hides after scrolling down, a tap on the text shows it
  again without opening the word picker (the hidden-bar screenshot is attached to the result). The
  left-edge swipe back does not work in the reader yet and is tracked in #118.
- `WatchImageViewerUITests` (#71): the picture is in the text with its description as its label, one without a
  description reads "Image", a tap opens the viewer (screenshots `watch-image-viewer`, `-zoomed` after a double
  tap), and *Close* returns to the reader at the same position; a later picture is reached by scrolling (short
  slow drags held at their end, so the short seed does not fling past it) and opened. `WatchAccessibilityChecksTests` also opens the viewer
  at AX5: *Close* is labelled and hittable and every control has a label.
- `WatchAutoScrollUITests`: *Start Auto-Scroll* moves the text by itself, a tap pauses it (the text stays
  put, screenshot `watch-autoscroll-paused`) and *Stop Auto-Scroll* in the menu stops it.
- `WatchBookmarksUITests`: *Add Bookmark* turns into *Bookmarked*, *All Bookmarks* lists the bookmark
  (screenshot `watch-bookmarks` attached to the result), and a tap on it closes the menu.
- `WatchHighlightsUITests` (#165): *Highlight…* opens the picker on the word at the reading line, *Set Start*,
  two words further, *Save* (screenshot `watch-highlight-picker`); the paragraph then reads "Highlighted",
  *All Highlights* lists the passage (screenshot `watch-highlights`), a tap closes the menu, and swipe to delete
  removes it. `WatchAccessibilityAuditTests` audits the reader with a highlight (`-UITestingSeedHighlights`),
  the picker (choosing the start and the end) and the list (also at AX5); `WatchAccessibilityChecksTests`
  checks the labels of the picker and the list and that their controls are hittable at AX5.
- `WatchChaptersUITests`: *Reading Options* has one *Chapters* row reading the current chapter (#172); it
  pushes the chapter list, which marks the current chapter as selected (screenshot `watch-chapters`), and a
  tap on a chapter closes the menu. In a long book (`-UITestingSeedLongBook`) a jump to the last chapter lands
  with its heading at the top of the screen and does not move afterwards (#174, screenshot `watch-chapter-jump`).
- `WatchAccessibilityChecksTests`, on the same screens:
  - every button, switch, stepper, slider and link has a non-empty label that does not look like a raw
    identifier: SF Symbol names (`list.bullet`, `gearshape`), file names (`sample.epub`), camelCase or
    snake_case identifiers, document hashes;
  - key elements: the book row is one actionable element whose label has title, author and progress (and
    starts with "New" for a book not opened yet, which is gone after opening it: `testNewBookBadgeUntilOpened`); the
    toolbar buttons are labelled *Settings* / *Reading Options*; the text size stepper reads "Text Size" with
    the value "n points"; the *Chapters* row of *Reading Options* reads the current chapter, and in the
    chapter list it pushes the current chapter is *selected* (its checkmark is hidden); the typography preview is labelled "Text preview";
  - launched at the largest accessibility text size (`-UIPreferredContentSizeCategoryName
    UICTContentSizeCategoryAccessibilityXXXL`), the primary controls of each screen exist and are hittable
    (scrolling with swipes where a list is longer than the screen).
  - Skipped by the label check: the navigation back button that watchOS draws for `NavigationStack`
    (identifier `BackButton`). It is a system control the app cannot label; on the watchOS 11 simulator it
    has an empty label in the UI-test tree.

Accessibility identifiers used by the tests: `libraryRow`, `settingsButton`, `readerBlock`,
`readerOptionsButton`, `chaptersLink`, `chapterButton`, `textSizeStepper`, `typographyLink`, `typographyPreview`,
`addBookmarkButton`, `bookmarksLink`, `bookmarkRow`, `highlightButton`, `highlightsLink`, `highlightRow`,
`noHighlights`, `highlightCursor`, `highlightPickerPosition`, `highlightPreviousWordButton`,
`highlightNextWordButton`, `highlightSetStartButton`, `highlightSaveButton`, `highlightCancelButton`.

Launch arguments (handled only in Debug builds, see `WatchApp/Support/UITestingSupport.swift`; Release
builds ignore them):
- `-UITesting`: books in a fresh temporary directory, positions and typography in a private `UserDefaults`
  suite emptied at launch, and WatchConnectivity not started (no iPhone needed, nothing arrives meanwhile).
- `-UITestingSeedSampleBook`: the same, plus one tiny built-in public-domain sample book, stored exactly as a
  transfer from the iPhone would be (LZFSE-compressed JSON).
- `-UITestingSeedHighlights` (with `-UITestingSeedSampleBook`): the seeded book has one highlight ("Alice was
  beginning …", in its first paragraph), for the audits of the tinted reader and the list.
- `-UITestingNewBook` (with `-UITestingSeedSampleBook`): the seeded book has never been opened, so its row shows
  the *New* badge. The covers seed (`-UITestingSeedCovers`) also marks its newest book new, so the covers
  screenshots show the badge at the default and the largest text size.

CI runs them in `accessibility.yml` (job `watch`, in parallel with the iOS audit; same triggers: nightly on `main`,
manual run from the Actions tab, PRs labelled `accessibility`; see "Automated audit" in the iOS section). They
are not part of the PR-blocking macOS workflow. Per-test time limits and a 30-minute job timeout stop a hung
simulator, and the job always prints the findings and uploads `watch-accessibility-xcresult`. Locally:

```sh
xcodegen generate
xcodebuild test -project Folito.xcodeproj -scheme FolitoWatch \
  -destination 'platform=watchOS Simulator,name=Apple Watch Series 10 (46mm)' \
  -only-testing:FolitoWatchUITests CODE_SIGNING_ALLOWED=NO
```

#### Accepted audit findings

| Element | Audit type | Why it is accepted |
|---|---|---|
| Typography preview (`typographyPreview`) | Dynamic Type, Contrast, Text clipped | As on iOS: it shows the book text exactly as the reader will, at the reader's point size and theme colours. |
| Settings toolbar button (`settingsButton`) | Hit region only | A system toolbar item (`ToolbarItem(placement: .topBarTrailing)` with a `Label`); watchOS draws and sizes it, the app sets no frame. The audit reported "Hit area is too small" for it on the empty library only (the same button passes on the library with a book). |
| Book text (`readerBlock`) | Dynamic Type, Text clipped | The reader uses its own text size (it follows Dynamic Type only with *Match System Text Size*, off by default); blocks at the top and bottom edge of the scroll view are partly off screen by design. Contrast is *not* accepted (the palettes are checked in `ReaderAccessibilityTests`). |

Anything else fails the test. To accept a new finding, add it to `isAccepted(_:)` in
`WatchAccessibilityAuditTests.swift` *and* to this table with the reason.

### Testing manually

**VoiceOver on the watch** (Watch app on iPhone › Accessibility › VoiceOver, or Settings › Accessibility on
the watch; triple-click the crown if the shortcut is on):
1. Library: swipe through rows; each reads "title, author, n% read". Swipe up/down on a row: *Delete*,
   then check the confirmation and *Cancel*.
2. Open a book: swipe through paragraphs; set the rotor (two-finger twist) to *Headings* and swipe
   up/down to jump between chapter titles. Check *Reading Options* and, if sync is on, the sync glyph label.
3. A paragraph's *Look Up a Word* action opens the word picker; on the cursor, swipe up/down: the new
   word and "word n of m" are announced, with a click. Look up a word offline: the failure message is read
   and the failure haptic plays.
4. Settings: steppers read their value; Reset and Remove Credentials ask for confirmation.
5. In a book, the two-finger scrub (Z shape) on any paragraph returns to the Library (#118).

**Swipe back from the reader** (#118, real watch; the simulator's synthesized drag is not a real edge touch):
1. Open a book and, with the top bar shown, swipe right from the very left edge of the screen: the Library
   returns.
2. Scroll down until the bar hides and swipe right from the left edge again: the Library returns.
3. Drag up or down starting at the left edge, and drag right starting in the middle of the text: the book
   stays open (the first scrolls only if it starts outside the 12 pt edge strip; the second does nothing).
4. Tap the first word of a line at the very left edge (inside the 12 pt edge strip) with the bar shown: the
   word picker opens on that word. With the bar hidden, the same tap shows the bar.

**Text size** (watch Settings › Display & Brightness › Text Size, and Accessibility › Bold Text): at the
largest size check that the library, Settings, menus and the word picker scroll without clipped text. Turn on
*Typography › Match System Text Size* and check the book text follows the Text Size slider.

**Increase Contrast** (Accessibility › Increase Contrast; or Xcode's Environment Overrides) with each theme.

**Always On:** lower the wrist while reading (or Xcode's watch simulator: Device › Always On): the page
dims, sepia turns dark, the sync glyph disappears, and raising the wrist keeps the same paragraph.

**Complications:** add Folito to a face (circular, corner, inline, rectangular) and to the Smart Stack. With
VoiceOver, each reads "Folito, n% of <title>"; lock the watch (wrist off) and check that the title disappears
and only the percentage stays; pick a tinted face and check the gauge takes the tint. Tap each: the book
opens at its position (or the library, from "Start reading").

**Accessibility Inspector** (Xcode › Open Developer Tool) can inspect the watch simulator: check labels,
values and traits of the elements above and run *Audit* on each screen.

### Known gaps

- Not yet built or run on a simulator or device (no macOS runner was available); the checklist above,
  the watch unit tests and the watch UI tests must be run once CI is back.
- The AX5 launch argument (`-UIPreferredContentSizeCategoryName`) is the documented way to force a text size
  on iOS; that the watch simulator honours it the same way is assumed, not yet verified. The label checks
  only see elements that are in the accessibility tree (on-screen rows of lazy lists).
- The reader holds a few chapters at a time (`ChapterWindow`, #181): the chapter being read and the one before
  it, with the next chapter appended below while reading forward and the previous one prepended above while
  reading up, in a plain stack (a lazy one only for a window of more than 400 blocks). Scrolling is continuous in
  both directions; there is no "Previous Chapter" control any more. VoiceOver reaches the headings of the loaded
  chapters; use *Reading Options › Chapters* to jump further.
- The reader puts nothing in the leading / `.cancellationAction` toolbar slot: on watchOS an item there
  replaces the back button (#106). `WatchReaderTopBarTests` checks the auto-hiding bar on the simulator; on a
  real watch it still needs a manual check.
- The left-edge swipe back (#118) is the reader's own recogniser (`EdgeSwipeBack`, a 12 pt strip along the left
  edge), because watchOS turns off the navigation stack's edge pan while the bar is hidden and the scroll view
  and text taps took edge touches while it was shown. `EdgeSwipeBackTests` checks the thresholds and
  `WatchReaderTopBarTests` the swipe on the simulator; the feel on a real watch (and that it does not fight the
  system's own edge pan when the bar is shown) needs the manual check above. The strip forwards taps to the
  text under it (`EdgeSwipeBack.tapTarget`, also in `EdgeSwipeBackTests`), so the first word of a line can
  still be looked up there; a vertical drag that starts in the strip does not scroll (the crown and the rest
  of the screen do). It is an overlay on purpose: a drag gesture on the scroll view or any ancestor, even a
  simultaneous one, stops the watchOS scroll view from panning.
- *Match System Text Size* is synced with the iPhone like the rest of the typography; the iPhone preview
  does not apply the watch's text size.
