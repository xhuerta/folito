<p align="center">
  <img src="docs/readme/icon.svg" width="128" height="128" alt="Folito app icon">
</p>

<h1 align="center">Folito</h1>

<p align="center">
  An EPUB reader for Apple Watch. Bring your own books; no account needed.
</p>

<p align="center">
  <a href="https://folito.app/"><b>Website</b></a>
  &nbsp;·&nbsp;
  <a href="https://folito.app/privacy.html"><b>Privacy</b></a>
  &nbsp;·&nbsp;
  <a href="https://folito.app/support.html"><b>Support</b></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/readme/chips-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/readme/chips-light.svg">
    <img src="docs/readme/chips-light.svg" width="582" height="30" alt="Reads offline on the watch · Optional KOReader Sync · VoiceOver &amp; Dynamic Type">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/xhuerta/folito/actions/workflows/linux.yml"><img src="https://github.com/xhuerta/folito/actions/workflows/linux.yml/badge.svg" alt="Linux CI status"></a>
  <a href="https://github.com/xhuerta/folito/actions/workflows/macos.yml"><img src="https://github.com/xhuerta/folito/actions/workflows/macos.yml/badge.svg" alt="macOS CI status"></a>
</p>

## What it does

A full reading app, designed for the smallest screen you own.

<table>
  <tr>
    <td width="33%" valign="top">
      <img src="docs/readme/books.svg" width="44" height="44" alt=""><br>
      <b>Your books, on your wrist</b><br>
      Import <code>.epub</code> books on your iPhone (Files, share sheet or the import button); they are sent to your watch, where you read them, offline. Covers, series and descriptions come from the EPUB itself; a large library can be searched, sorted, browsed by author or series and organised into your own collections. The reader estimates the time left in the chapter and the book from your own reading speed, and a watch-face complication or the Smart Stack shows your progress and takes you back to your page.
    </td>
    <td width="33%" valign="top">
      <img src="docs/readme/typography.svg" width="44" height="44" alt=""><br>
      <b>Typography your way</b><br>
      Adjustable typography (typeface, size, spacing, themes) from the watch or the iPhone.
    </td>
    <td width="33%" valign="top">
      <img src="docs/readme/lookup.svg" width="44" height="44" alt=""><br>
      <b>Look up any word</b><br>
      Offline word lookup on the watch with free Wiktionary-based dictionaries you download in the iPhone app.
    </td>
  </tr>
  <tr>
    <td width="33%" valign="top">
      <img src="docs/readme/sync.svg" width="44" height="44" alt=""><br>
      <b>Optional progress sync</b><br>
      Continue in KOReader, Readest and other apps through a KOReader Sync server or your Readest account. Off unless you choose a service; the app does not provide one.
    </td>
    <td width="33%" valign="top">
      <img src="docs/readme/accessibility.svg" width="44" height="44" alt=""><br>
      <b>Built for everyone</b><br>
      VoiceOver, larger text sizes and Dark Mode are supported.
    </td>
    <td width="33%" valign="top">
      <img src="docs/readme/privacy.svg" width="44" height="44" alt=""><br>
      <b>Private by design</b><br>
      No DRM-protected books. No accounts with the developer, no ads, no analytics.
    </td>
  </tr>
</table>

Folito works **without an account and offline** with your own EPUB files. Reading progress can optionally be synced with any server that speaks the **KOReader Sync** protocol (KOReader's, Readest's, or your own) or with **Readest Cloud** (your Readest account, the service the Readest apps and the Readest plugin for KOReader use). It installs on your watch with a free Apple account (Personal Team): no paid developer program and no iCloud or push notifications. The only capability is an App Group shared with the watch complications; a Personal Team that cannot use it can turn it off (see [Signing](#signing-with-a-free-personal-team)).

## Contents

- [Using it without an account](#using-it-without-an-account)
- [Architecture](#architecture)
- [Building](#building) · [Signing](#signing-with-a-free-personal-team) · [Installing](#installing-on-iphone-and-apple-watch)
- [Complications and Smart Stack](#complications-and-smart-stack) · [Siri and Shortcuts](#siri-and-shortcuts) · [Progress sync (optional)](#progress-sync-optional)
- [Typography](#typography) · [Dictionary](#dictionary-word-lookup) · [Time remaining](#time-remaining) · [Importing EPUBs](#importing-epubs) ([covers and book details](#covers-and-book-details)) · [Languages](#languages)
- [Releasing to TestFlight / App Store](#releasing-to-testflight--app-store-without-a-mac)
- [Limitations](#limitations) · [Development](#development) · [Documentation](#documentation)
- [License](#license) · [Third-party components](#third-party-components)

## Using it without an account

Sync is **optional**; you don't need any account (Readest, KOReader or otherwise) to read.

1. Import your EPUBs in the iPhone app (**+ › Import EPUB**, or "Open in Folito" from Files or the share sheet), or download free ones from a catalog (**+ › Catalogs**). They are sent to the watch automatically.
2. Read on the watch. Your position is stored on the watch itself and everything works offline.
3. With no sync service chosen (*None*), the app makes no sync requests and shows no sync prompts or indicators. The only other network uses are downloading a dictionary when you tap *Download* in *Settings › Dictionaries* (looking words up is offline) and, only if you ask, looking up missing book details on Open Library (*Find Details Online*, or *Settings › Book Details*, off by default), and reading a book catalog when you open one in *Catalogs*.
4. If you later want to sync, go to *Settings › Progress Sync* on the iPhone (see [below](#progress-sync-optional)). You can turn it off at any time with *Turn Off Sync and Remove Login* (*Sign Out* for Readest), which deletes the credentials from the iPhone and the watch and clears pending progress (also available in the watch's Settings → *Remove credentials*).

## Architecture

```
Packages/ReaderCore   SwiftPM package (pure logic, also tested on Linux):
                      EPUB parsing, XPointer, sync connectors (KOReader Sync,
                      Readest), document hash.
iOSApp/               iPhone app (SwiftUI): imports EPUBs and sends them to the watch.
WatchApp/             watchOS app (SwiftUI): reader and sync.
WatchWidgets/         watchOS widget extension: complications and Smart Stack widget.
WidgetShared/         Snapshot, deep links and complication views (watch app + extension).
Config/               Build settings (xcconfig).
project.yml           XcodeGen spec (the .xcodeproj is not checked in).
```

- The watch app is a single-target watchOS app (`WKApplication = true`) paired with the iPhone app via `WKCompanionAppBundleIdentifier`. The iPhone app embeds the watch app.
- Both apps depend on `ReaderCore`.
- Optional sync goes through one **connector** at a time ([docs/SYNC_CONNECTORS.md](docs/SYNC_CONNECTORS.md)): a KOReader Sync–compatible server that you configure (the suggested default URL is `https://sync.koreader.rocks`, but it is not used until you save a username and password), or Readest Cloud with your Readest account ([docs/READEST_SYNC.md](docs/READEST_SYNC.md)).

## Building

Requirements: macOS with Xcode 15 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
cp Config/Local.xcconfig.example Config/Local.xcconfig   # edit it (see below)
xcodegen generate
open Folito.xcodeproj
```

### Signing with a free Personal Team

1. In Xcode: Settings → Accounts → add your Apple ID. Note your **Team ID** (10 characters).
2. Edit `Config/Local.xcconfig` (ignored by git):
   ```
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   WR_BUNDLE_ID = com.yourname.folito
   ```
   The identifier must be **globally unique**; the watch app's will be `WR_BUNDLE_ID.watchkitapp`. You can also pass `DEVELOPMENT_TEAM=...` to `xcodebuild`.
3. Run `xcodegen generate` again if you changed anything.

With automatic signing, Xcode creates the provisioning profiles. The only entitlement is the App Group `group.<WR_BUNDLE_ID>` that the watch app shares with its complications (widget extension, `WR_BUNDLE_ID.watchkitapp.widgets`). If Xcode reports that your Personal Team does not support App Groups, add these two lines to `Config/Local.xcconfig` (they are in `Local.xcconfig.example`):

```
WR_WATCH_ENTITLEMENTS =
WR_WIDGETS_ENTITLEMENTS =
```

Everything else works the same; the complications then always show "Start reading". The extension counts as one more identifier towards the Personal Team's weekly limit.

### Installing on iPhone and Apple Watch

1. Enable **Developer Mode** on the iPhone (Settings → Privacy & Security → Developer Mode) and on the Apple Watch (Settings → Privacy & Security → Developer Mode, or from the Watch app on the iPhone). Both restart.
2. Connect the iPhone by cable and trust the computer. The watch must be paired and unlocked.
3. In Xcode select the `Folito` scheme and your iPhone as the destination, then Run. This also installs the watch app.
4. If it doesn't appear on the watch, open the Watch app on the iPhone → Folito → "Install". Alternatively, choose the `FolitoWatch` scheme and your watch as the destination.
5. On the iPhone: Settings → General → VPN & Device Management → trust your developer certificate.

> [!NOTE]
> **7-day limit:** with a Personal Team, the signature expires after 7 days. Reinstall from Xcode (Run) to renew it; data is kept if you reinstall without deleting the app. There is also a limit of 3 active apps and of new identifiers per week.

## Complications and Smart Stack

The watch app includes a WidgetKit extension (`WatchWidgets/`, shared code in `WidgetShared/`) with one widget in four families:

| Family | Shows |
|---|---|
| Circular | Progress gauge with the percentage and a book symbol |
| Corner | Book symbol with a curved progress gauge |
| Inline | "45% · Book title" (shortens, then drops, the title when space runs out) |
| Rectangular (also the Smart Stack) | Title, current chapter, progress bar and the estimated time left in the chapter ("12 min left in chapter") |

- Tapping opens the book at its saved position (`folito://book/<id>`); with no book in progress it shows "Start reading" and opens the library (`folito://library`).
- The watch app writes a small snapshot (book id, title, chapter, percentage, minutes left in the chapter) to the App Group whenever it saves the reading position, once the words of a newly opened book are counted and when the book is closed, then reloads the timelines.
- With progress sync on, the watch also asks the sync service for that book's position at launch, when the app comes to the foreground and in watchOS background refresh (a few times per hour at most, one request each). A position read further on another device (not the watch's own, and not one you answered *Stay Here* to) is shown by the complications, the Smart Stack and the watch Library; the reader does not move until you open the book and accept "Continue where you left off?". A declined position is not offered again until the service holds a new one.
- The minutes left are the same estimate as the reader's [time remaining](#time-remaining) line (at least 1 min); turning off *Settings › Show Time Remaining* hides them in the complications too, and they stay hidden until the book's words are counted. The timeline never polls (`.never`).
- Tinted faces colour the gauge and symbol only; on a locked watch the title and chapter are hidden and only the percentage stays; Always On dims the accent. VoiceOver reads "Folito, 45% of <title>".
- CI renders every family (default, tinted, redacted, Always On, placeholder) as the `complication-screenshots` artifact of the macOS workflow (watch job).

## Siri and Shortcuts

The watch app declares two App Intents (`WatchApp/Intents/ReadingIntents.swift`), available in Siri, the Shortcuts app and, on Apple Watch Ultra, the Action button, with no setup:

| Intent | Siri phrases (App Shortcuts) | Opens |
|---|---|---|
| **Continue Reading** | "Continue reading in Folito", "Resume my book in Folito" | The book last read on the watch (the one the complications show), at its saved position. Without one, the newest started book that is not finished; with none, the library, and Siri says there is no book in progress (or that the watch has no books yet). |
| **Open Book** (parameter: a book of the watch library) | "Open *title* in Folito", "Read *title* in Folito" | That book at its saved position. Books are found by title or author, ignoring case and accents. |

- Both open the app through the same deep links as a complication tap (`folito://book/<id>`, `folito://library`), so the reader restores the position exactly as it does from the watch face.
- The phrases are localized in all eight languages (`WatchApp/Resources/AppShortcuts.xcstrings`, see [docs/LOCALIZATION.md](docs/LOCALIZATION.md)).
- Smart Stack and Siri suggestions: the app donates *Continue Reading* each time a book is opened in the reader, so the system can learn when it is useful; the reading-progress widget keeps its own relevance (a book read in the last few hours ranks higher). Donations and the book titles Siri matches stay on the watch.

## Progress sync (optional)

Only needed if you want to continue the same book in other readers. In *Settings › Progress Sync* on the iPhone choose **None**, **KOReader Sync** or **Readest**. Only one service is active at a time; switching drops progress still queued for the previous one.

### Readest (your Readest account)

Choose **Readest** and sign in with the email and password of an existing Readest account (create it in a Readest app; Folito does not create accounts). Progress then syncs with the Readest apps and with KOReader devices (for example a Kobo) that use the **Readest plugin for KOReader** with the same account.

- The iPhone signs in once and sends the session to the watch, which syncs and renews it on its own. The password is never stored. *Sign Out* removes the session from both devices.
- Books are matched by the same file hash KOReader uses (plus Readest's metadata hash), so use the **same EPUB file** on every device.
- Positions are KOReader XPointers at paragraph granularity. The Readest apps only move forward automatically, so going back on the watch doesn't pull an open Readest app back.
- **Bookmarks and highlights** of EPUB and KEPUB books sync with Readest too, as Readest notes: those made on the watch show in the Readest apps (and on KOReader devices with the Readest plugin), and bookmarks and highlights made there show on the watch (and the highlights in the book's details on the iPhone). The watch syncs them when a book is opened and, after a change, when it is closed; a highlight that runs into the next chapter file is sent as one note per file. Every Readest highlight (underline and squiggly too) shows as a normal Folito highlight; its color and note stay in Readest. Books in other formats, and KOReader Sync, sync only the reading position. "Sync Progress for This Book" turned off keeps the book's notes off Readest as well.
- Folito is not affiliated with Readest; it uses the same sync API as Readest's own KOReader plugin. Details and limitations: [docs/READEST_SYNC.md](docs/READEST_SYNC.md).

**Readest library on the iPhone.** While you are signed in to Readest, the iPhone Library also lists the books in
your Readest library, like iCloud Drive in Files: books that are only in Readest show their cover and an
`icloud.and.arrow.down` button (tap to download; the same file arrives, so the position syncs exactly, and it is
then sent to the watch), local books that are also in Readest show a small `checkmark.icloud`. Touch and hold or
swipe a book for **Upload to Readest**, **Remove Download** (keeps it in Readest) and **Delete** (this iPhone only,
or Readest too after an explicit confirmation). A filter menu shows All / On This iPhone / In Readest. Uploads
happen only when you ask, or with **Upload Imported Books Automatically** (off by default) in *Settings › Progress
Sync*, which also shows your Readest storage. Readest-only books never go to the watch. KOReader Sync has no
library, so it has no badge: it syncs positions for every book by file hash.

### KOReader Sync (any KOSync server)

Folito uses the same server and matching method as your other readers so progress is shared.

| Reader | Where | Document matching method |
| --- | --- | --- |
| **Readest** | Settings → Integrations → **KOReader Sync**: same server as in Folito (default `https://sync.koreader.rocks`), plus that server's username and password | **File Content** (hash of the file content) |
| **KOReader** | Tools → **Progress sync** → set the custom server and account | **Binary** (hash of the binary file) |

Both methods compute the same partial MD5 hash of the file content, so the same EPUB is recognized on every device. It must be the **same file** (not repackaged).

**Server.** Use the public `https://sync.koreader.rocks` or host your own with [koreader-sync-server](https://github.com/koreader/koreader-sync-server). Enter the same URL in every app.

### HTTP servers (ATS)

**https** is used by default. iOS and watchOS block `http://` via App Transport Security (ATS), so Folito declares only `NSAllowsLocalNetworking` in both `Info.plist` files (via `project.yml`): it allows `http://` to the **local network** (IP addresses, `.local` names and dotless names such as `http://nas:5200`) without disabling ATS for anything else.

- LAN server over http: works as is. The iPhone app shows an orange warning when it sees `http://` (traffic is not encrypted; use it only on a trusted network).
- Public domain name over **http**: iOS blocks it. A reverse proxy with https is recommended. If you still need it, add an exception for that domain only in `project.yml` (in both targets, `Folito` and `FolitoWatch`) and run `xcodegen generate`:

```yaml
NSAppTransportSecurity:
  NSAllowsLocalNetworking: true
  NSExceptionDomains:
    sync.example.org:
      NSExceptionAllowsInsecureHTTPLoads: true
```

`NSAllowsArbitraryLoads` is not used.

## Typography

On the watch (reader menu, list icon → *Typography*, or Settings) and in the iPhone app (*Reading* tab, with live preview) you can change: typeface (SF, serif/New York, rounded, monospaced), size, line spacing, margins, paragraph spacing, alignment (left/centered), bold, heading scale, letter spacing and theme (dark, dim, sepia, high contrast), plus several presets and "Reset to defaults". On the watch, *Match System Text Size* makes the book's text size follow the system text size.

- Changes made on the iPhone are sent to the watch over the settings channel (`updateApplicationContext`) and changes made on the watch are published to the iPhone. The **latest change** wins (by timestamp). See [docs/WATCH_CONNECTIVITY.md](docs/WATCH_CONNECTIVITY.md).
- When a setting changes, the reader keeps the current block as the anchor; fonts are computed once per change and styled text is cached per block, so the `LazyVStack` is not rebuilt entirely.
- Font size: the old setting is migrated automatically.
- SwiftUI limitations on watchOS: no justified text or automatic hyphenation (left/centered alignment and letter spacing are offered instead). No custom fonts are bundled: they would increase the app size and their licenses would need review; only system fonts are used.

## Dictionary (word lookup)

watchOS doesn't allow selecting text in `Text` or showing the system dictionary, so there is a "lookup mode": tap a paragraph (or reader menu → *Look up a word*), turn the **Digital Crown** to move the cursor between words (there are also ‹ › buttons) and press *Look up*. It shows part of speech, definitions and an example, with scrolling.

- **Works offline.** In the iPhone app, *Settings › Dictionaries* lists one monolingual dictionary per app language (en, es, fr, de, it, pt, ja, zh) with its size, source and licence. *Download* fetches it, converts it to a compact indexed file and sends it to the watch; *Update* and *Delete* work the same way.
- Source: [reader.dict](https://www.reader-dict.com) StarDict files built from Wiktionary (CC BY-SA 4.0). Credits are shown in the dictionary list, in *Settings › Acknowledgements* and on the watch (*Settings › Dictionary Credits*).
- The dictionary of the book's language (`dc:language`) is tried first, then the other installed ones. Lowercase forms, inflected forms listed by the source ("ran" → "run") and simple reductions (plurals, -ed, -ing) are tried.
- Details (format, pipeline, licences, adding a source): [docs/DICTIONARIES.md](docs/DICTIONARIES.md).
- Watch settings: *Tap paragraph to look up* and the list of installed dictionaries.

## Time remaining

The watch's *Reading Options* start with how far you are into the book ("38% read", the number the Library
shows) and an estimate such as "12 min left in chapter · 3 hr, 20 min in book" (*Settings › Show Time Remaining*
hides the estimate; the percentage stays). It counts the words left (Chinese and Japanese by characters) and
divides by your reading speed: 200 words or 500 characters per minute at first, then learned from the time you
spend on each page of about 50 words, with a moving average that ignores pages skimmed in under 2 seconds,
pauses over 5 minutes and implausible speeds. The speed is stored only on the watch. The iPhone library shows
the time left in each book the watch has opened. `ReadingTimeStore` (ReaderCore) holds the latest estimate per
book, and the rectangular complication and Smart Stack show the minutes left in the chapter.

## Bookmarks

On the watch, *Reading Options › Bookmarks › Add Bookmark* marks the line at the top of the screen (once
it is marked the button reads *Bookmarked*). *All Bookmarks* lists the book's bookmarks, newest first, with
the chapter, the first words at the mark and the percentage; tap one to jump there, swipe left (or use the
VoiceOver action *Delete Bookmark*) to delete it. Bookmarks are stored per book on the watch only
(`BookmarkStore` in ReaderCore, next to the reading position): they survive the iPhone sending the book again
and are removed with the book or by *Settings › Reset*. They are not synced to the iPhone. With Readest as the sync
service they sync with Readest's bookmarks (EPUB and KEPUB books, see [Readest](#readest-your-readest-account)); a
deleted bookmark is kept as a small tombstone so the deletion reaches Readest.

## Highlights

On the watch, *Reading Options › Highlights › Highlight…* opens a word picker on the paragraph at the top of
the screen: turn the Digital Crown (or use the arrow buttons) to the first word, tap *Set Start*, move to the
last word (the passage may run into the next paragraphs of the chapter) and tap *Save*. Highlighted text gets a
subtle tinted background, tuned per theme so the text keeps its contrast. *All Highlights* lists the book's
highlights, newest first, with the passage, the chapter and the percentage; tap one to jump there, swipe left
(or use the VoiceOver action *Delete Highlight*) to delete it. With VoiceOver, every paragraph also has the
actions *Highlight This Paragraph*, *Highlight to End of Paragraph* and, once highlighted, *Remove Highlight*.

Highlights are stored per book next to the reading position (`HighlightStore` in ReaderCore). Each one keeps
its start and end as stable positions plus crengine XPointers, so it finds its text again after the book is
reprocessed, and it can be expressed as an EPUB CFI range (`HighlightCFI`).
The watch sends a book's highlights to the iPhone after every change (docs/WATCH_CONNECTIVITY.md,
"Highlights"); the iPhone shows them in the book's details, where each can be copied, shared or deleted (the
deletion reaches the watch too). With Readest as the sync service, the highlights of EPUB and KEPUB books sync with
Readest's annotations, both ways (see [Readest](#readest-your-readest-account) and
[docs/READEST_SYNC.md](docs/READEST_SYNC.md), "Notes").

## Auto-scroll

On the watch, *Reading Options › Auto-Scroll › Start Auto-Scroll* scrolls the text by itself. It is built but
not shipped yet: `FeatureFlags.autoScrollEnabled` (WatchApp/Logic/FeatureFlags.swift) is off, so the row is
hidden; the UI tests turn it on with `-UITestingEnableAutoScroll`. Turn the Digital
Crown at any time while it runs to change the speed (seven levels from 12 to 90 lines a minute, each about 1.4
times the one before, in lines so the pace is the same at every text size; the default, level 3, is 24 lines or
about 130 words a minute; the first start says so under the speed badge), tap the text to pause and again to
resume, and stop it from the same menu row. The speed is remembered for every book. The text glides at display
rate (a stack of the blocks around the reading line moved by an offset every frame, not repeated scroll jumps),
and the top bar and the scroll indicator are hidden while it runs; a tap pauses and brings the bar back, and
while paused the crown scrolls the text by hand. It pauses
when the wrist goes down (the screen dims), the app leaves the screen or a sheet opens, and shows
"Paused – Tap to Continue" at the same line when you look again; it stops at the end of the book. It runs only
while the screen is on: watchOS lets apps keep running with the screen off only for workouts, mindfulness,
alarms and similar sessions (`WKExtendedRuntimeSession`), and reading is not one of them. How long the screen
stays on after a tap is the watch's *Settings › Display & Brightness › Wake Duration*.

## Footnotes and endnotes

Note references are shown underlined in the accent colour; tapping one opens the note in a sheet, and closing
the sheet returns to the same line (VoiceOver: the actions rotor of the paragraph lists *Footnote 1*,
*Endnote 2*, ...). The iPhone finds the notes while it prepares the book (`NoteResolver` in ReaderCore) and
keeps each note's text with its reference, so the watch never loads the chapter that holds an endnote. It
recognises EPUB 3 `noteref` links and `footnote` / `endnote` / `rearnote` targets, and, for EPUB 2 books, a
short superscript or bracketed marker ("1", "[2]", "*") pointing to the start of a short paragraph that
begins with the same marker or links back. Referenced `<aside>` footnotes leave the text flow; endnote
sections stay readable as chapters. Books imported before this need to be imported again to get their notes.

## Pictures in the text

Pictures that are part of the book (a diagram, a hand-drawn note, an ambigram) appear where they are in the
text, fitted to the screen width, with a small badge that says they open. Tap one to see it full screen on black:
turn the Digital Crown to zoom (up to 3x), drag to pan, double-tap to switch between fit and zoomed; closing
returns to the same line. VoiceOver reads the picture's description (`alt` text), or "Image" when the book has
none, and a picture that cannot be shown (SVG, a damaged file) is replaced by its description.

Ornaments, separators and spacers (very small images, thin rules, images marked decorative or with an empty
`alt` outside a link) and the cover repeated on the first page are left out. The iPhone resizes the pictures
before sending the book (at most 1248 px on the longer side, about 3x zoom on the largest watch, JPEG) and caps
them at 8 MB per book; the watch decodes each picture at the size it is drawn and keeps only those near the page
in memory. Details: [docs/WATCH_CONNECTIVITY.md](docs/WATCH_CONNECTIVITY.md#images-in-the-text). Books imported
before this need to be imported again to get their pictures.

## Importing EPUBs

- From the iPhone: open an `.epub` with "Open in Folito" (share sheet in Files, Safari, etc.) or use the import button in the app. The app transfers them to the watch.
- Supported formats: **EPUB**, **KEPUB** (`.kepub.epub`, read like the same EPUB without Kobo's markup), **TXT** (UTF-8,
  UTF-16, Windows-1252 or Latin-1; paragraphs and chapter headings are detected), **TXTZ** (Calibre's zipped text,
  with its title, author and cover), **HTML** (`.html`, `.htm`, `.xhtml`: sloppy HTML is read leniently, chapters
  start at `<h1>`/`<h2>` headings, footnote links become notes), **HTMLZ** (Calibre's zipped HTML, with its title,
  author, cover and pictures) and **FB2** / **FBZ** (FictionBook, also `.fb2.zip`; UTF-8, Windows-1251 or
  KOI8-R; title, authors, series, annotation and cover, the nested sections as the table of contents, poems,
  epigraphs, pictures, and notes that open in place), and DRM-free Kindle books: **MOBI** / **PRC** / **AZW**
  (Mobipocket 6, uncompressed, PalmDOC or HUFF/CDIC compressed; chapters at page breaks, the NCX as the table of
  contents, `filepos` notes that open in place, pictures), **AZW3** (KF8, also the KF8 part of a combined MOBI;
  a combined file whose KF8 part can't be read falls back to its MOBI part) and PalmDOC `.pdb` texts. Title,
  authors, publisher, description, language and cover come from the EXTH metadata. The format is recognized from
  the file's content. PDF, comics (CBZ/CBR), DjVu, Kindle Print Replica (AZW4), Topaz and DRM-protected files
  (EPUB or Kindle) are refused with a message saying why (#162).
- If the watch app wasn't installed yet, nothing is lost: sync settings and pending books are resent automatically when the session activates, the watch app is installed, connectivity changes or you open the iPhone app. The watch reports which books it has, so missing ones are resent.
- The app exposes its Documents folder in the Files app (`UIFileSharingEnabled`).
- From an OPDS catalog: **+ › Catalogs** in the Library lists Standard Ebooks (new releases) and Project Gutenberg, and
  catalogs you add by address (Calibre, Calibre-Web, Kavita, Komga…, with an optional user name and password kept in
  the iPhone Keychain and sent only to that server over https). Catalogs are contacted only when you open
  them; *Download* takes the catalog's DRM-free EPUB (else KEPUB, else AZW3 / MOBI, else FB2, else HTML, else TXT) and imports it like any other file. See
  [docs/OPDS.md](docs/OPDS.md).
- From Google Drive (iPhone, builds with a Google OAuth client): **+ › Google Drive › Choose Books in Google Drive…**
  signs in to Google and opens Google's file picker in a browser window; pick one or more books and they are imported
  like any other file. Folito asks only for the `drive.file` scope, so it sees only the files you pick; nothing is
  uploaded, and the sign-in stays in the iPhone Keychain. Picking a file again says it is already in the library, or
  offers *Update* when it changed in Drive; *Check for Updates* checks the books imported from Drive. *Sign Out of
  Google Drive* forgets the sign-in and the Drive bookkeeping and keeps the books. Folders can't be chosen (open the
  folder in the picker and select its books). The OAuth client is set by the owner in the build configuration and
  never committed; without it the option is not shown. See [docs/GOOGLE_DRIVE.md](docs/GOOGLE_DRIVE.md).

### Covers and book details

Covers and metadata are read from the EPUB itself at import (`EPUBMetadataReader` in ReaderCore); nothing is
looked up online unless you ask (see below). The cover is the EPUB 3 `cover-image` item, else the EPUB 2 `<meta name="cover">`, else the
guide's `cover` reference, else the first image of the first page. A book without a usable cover (none, or SVG)
gets a placeholder like Apple Books': title and author on a colour picked from the title. Books imported
before covers existed get theirs the next time the Library opens, from the kept original file.

Tap a book in the Library for its details: a large cover, title, authors, series ("Book 2 of Dune", from
`calibre:series` or EPUB 3 `belongs-to-collection`), the description with a **More** button, publisher, year,
language, ISBN, the progress and time left reported by the watch, and the same actions as the row's menu.
*Upload to Readest* also uploads the cover (`cover.png`), so the Readest apps show it.

### Search, sort and browse (iPhone)

- **Search.** From eight books on, the Library has a search field at the top (*Search Library*). It filters as you
  type, by title, author and series, ignoring case and accents ("miserables" finds *Les Misérables*), and covers the
  books only in Readest too. Several words must all be found (in any of the three). Opening a book from the
  results and coming back keeps the search.
- **Sort** (the ↑↓ *Sort and Browse* menu): *Recently Read* (default; unfinished books first, then by the last
  reading activity: a new position reported by the watch, a read status change, a change of the Readest row, or
  the import), *Recently Added*, *Title* and *Author* (A to Z, as the names are written, then series order).
- **Browse**: *All Books*, *By Author* (a section per author; a book with two authors is in both) or *By Series* (a
  section per series, books in series order, fractional positions such as 2.5 included, then *Not in a Series*).
  Series come from the EPUB, or for a book only in Readest from its Readest metadata.
- **Collections** (*By Collection* in the *Browse* menu): your own groups of books, such as "To Read" or
  "Book Club". A book can be in several collections. Add a book from its context menu (*Add to Collection…*) or
  from its details, or several at once with *Add Books to a Collection*; take it out the same ways (*Remove from
  Collection*). *Manage Collections* creates, renames, reorders (*Edit*) and deletes them; deleting a collection
  asks first and never deletes its books. *By Collection* lists a section per collection, in your order, then the
  books in none under *Not in a Collection*. Collections are kept on the iPhone only (not sent to the watch or to
  Readest).
- Search, sort and browse combine with the filter menu (*All*, *On This iPhone*, *In Readest*, *Hide Finished*).
  The sort order and the browse mode are remembered. The watch Library is unchanged.

**Missing details from Open Library (optional, iPhone only).** For a book whose EPUB has no cover or description,
*Find Details Online* in its details looks it up on [Open Library](https://openlibrary.org) (free, no key, run by
the Internet Archive) and shows the match, or up to five, to confirm; *Use This Cover* and *Use Description* are
separate choices. *Settings › Book Details › Find Missing Details Online* (**off by default**) does the same, once
and only for unambiguous matches, for books imported afterwards, and *Look Up Missing Details Now* for the existing
library. Only the ISBN, or the title and first author, is sent. Online values only fill fields the EPUB lacks, are
marked "From Open Library", never change the EPUB file (so its hash and sync are unaffected), and *Remove Online
Details* reverts to the EPUB's data. An accepted cover is also used for the watch and, if you upload the book,
as its Readest cover. See [docs/ONLINE_METADATA.md](docs/ONLINE_METADATA.md).

The watch shows a small cover (a JPEG of a few KB sent with the book) next to each title in its Library.
*Settings › Show Covers* on the watch is on by default; turning it off brings back the text-only rows.

## Languages

The iPhone and watch apps are localized in English (base), Spanish, French, German, Italian, Portuguese (Brazil), Japanese and Simplified Chinese, using Xcode String Catalogs (`Localizable.xcstrings` and `InfoPlist.xcstrings` in `iOSApp/Resources` and `WatchApp/Resources`). `python3 scripts/check_strings.py` (also run in Linux CI) checks that no translation is missing; how to add strings or languages: [docs/LOCALIZATION.md](docs/LOCALIZATION.md).

## Releasing to TestFlight / App Store without a Mac

The whole process (build, sign with cloud signing and upload to TestFlight) runs in GitHub Actions on a macOS runner, with a paid Apple Developer Program membership and an App Store Connect API key (Admin role). Step-by-step guide: [docs/RELEASE.md](docs/RELEASE.md).

- Workflow: `.github/workflows/release.yml` (*Actions → Release → Run workflow*). With `dry_run = true` (the default) it needs no secrets: it generates the project with XcodeGen, makes an unsigned Release archive and shows what would be uploaded. With `dry_run = false` (or when pushing a `v1.0.0` tag) it signs and uploads the build.
- Secrets: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (the .p8 in plain text or base64), `APPLE_TEAM_ID`. Variables: `BUNDLE_ID_BASE` (your identifier; the watch app uses `.watchkitapp` and its complications `.watchkitapp.widgets`) and, optionally, `APP_NAME`.
- App Store Connect metadata (English and Spanish), privacy answers, reviewer notes and rejection risks: [docs/appstore/](docs/appstore/). Privacy policy and support page (the project website, in the app's 8 languages): [docs/site/](docs/site/), generated from [docs/site-src/](docs/site-src/) by `python3 scripts/site/build.py`.

## Limitations

- Position granularity is the **start of the paragraph** (XPointer): syncing with KOReader/Readest lands on the paragraph, not the exact word or line.
- If the remote XPointer can't be resolved (for example, the book reflows differently), the progress **percentage** is used instead.
- The app doesn't use iCloud because of the free-account restriction. Its only App Group (watch app and complications) can be turned off for a free account, which leaves the complications on their placeholder.
- DRM-protected books are not supported (Kindle books included: Folito never decrypts), nor are PDF, comics, DjVu,
  Print Replica (AZW4) and Topaz files.
- TXT and FB2 books have no KOReader-compatible XPointers (KOReader lays these formats out differently): their
  progress syncs with KOReader / Readest by percentage. The same goes for HTML and HTMLZ books, which Folito cuts into
  chapters at their headings while KOReader reads them as one document, and for MOBI, AZW and AZW3 books, whose
  XPointers are Folito's own (KOReader lays Mobipocket books out differently and doesn't read KF8). Bookmarks and
  highlights of these books do not sync with Readest.

## Development

Test the core (works on macOS and Linux):

```sh
cd Packages/ReaderCore
swift test
```

CI on GitHub Actions:

| Workflow | What it runs |
| --- | --- |
| [`linux.yml`](.github/workflows/linux.yml) | `ReaderCore` tests in `swift:6.0` |
| [`macos.yml`](.github/workflows/macos.yml) | iOS and watchOS apps built (XcodeGen, unsigned) and their unit tests run on simulators, as two parallel jobs; skipped for docs-only changes and draft PRs; `.xcresult` bundles are uploaded as artifacts. `ReaderCore` tests run on Linux. The screenshot UI suites run on pushes to `main` and on PRs labeled `ui` (iPhone suites in two shards), the App Store screenshots on pushes to `main` and on PRs labeled `screenshots` |
| [`accessibility.yml`](.github/workflows/accessibility.yml) | Accessibility audit with UI tests (slow): nightly on `main`, manually from Actions, or on PRs labeled `accessibility`; does not block PRs |

What runs where: [docs/TESTING.md](docs/TESTING.md). Future plans: [ROADMAP.md](ROADMAP.md).

## Documentation

| Document | Contents |
| --- | --- |
| [RELEASE.md](docs/RELEASE.md) | TestFlight / App Store release pipeline |
| [TESTING.md](docs/TESTING.md) | Test suites and where they run |
| [ACCESSIBILITY.md](docs/ACCESSIBILITY.md) | Accessibility support and audit |
| [LOCALIZATION.md](docs/LOCALIZATION.md) | Adding strings and languages |
| [WATCH_CONNECTIVITY.md](docs/WATCH_CONNECTIVITY.md) | iPhone ↔ watch transfer and settings sync |
| [SYNC_CONNECTORS.md](docs/SYNC_CONNECTORS.md) | Progress sync connectors and how to add one |
| [READEST_SYNC.md](docs/READEST_SYNC.md) | Readest Cloud protocol, mapping, terms |
| [DISCREPANCIES.md](docs/DISCREPANCIES.md) | Compatibility notes vs. KOReader/Readest: document hash, XPointer, KOSync |
| [PRIVACY_DATA_MAP.md](docs/PRIVACY_DATA_MAP.md) | What data is stored and sent, and where |
| [ONLINE_METADATA.md](docs/ONLINE_METADATA.md) | Optional lookup of missing covers and details on Open Library |
| [OPDS.md](docs/OPDS.md) | Browsing OPDS catalogs and downloading EPUBs from them |
| [GOOGLE_DRIVE.md](docs/GOOGLE_DRIVE.md) | Importing books from Google Drive, and the Google Cloud setup it needs |
| [EXPORT_COMPLIANCE.md](docs/EXPORT_COMPLIANCE.md) | Export compliance (encryption) |
| [ROADMAP.md](ROADMAP.md) | Future plans |
| [CONTRIBUTING.md](CONTRIBUTING.md) | How to contribute, CLA |

## License

Folito is **source-available**, not open source in the OSI sense. It is licensed under the [Functional Source License 1.1, ALv2 Future License](LICENSE.md) (SPDX: `FSL-1.1-ALv2`), © 2026 Xabier Lahuerta.

- **You can** read the code, modify it, build the app for yourself, use it for non-commercial education or research, and [contribute](CONTRIBUTING.md).
- **You can't** ship a competing product: a commercial app or service that substitutes for Folito or offers substantially the same functionality.
- **Each release becomes Apache-2.0** two years after it is published.
- The Folito name and icon are not covered by the license; forks need their own. See [TRADEMARKS.md](TRADEMARKS.md).

Contributions require signing the [CLA](CLA.md) (a one-line comment on your first pull request). [LICENSE.md](LICENSE.md) is the authoritative text.

## Third-party components

The apps link these packages, fetched by Swift Package Manager (not vendored in this repository). Their licenses are unaffected by Folito's license; their full license and NOTICE texts ship inside the iPhone app (*Settings › About › Acknowledgements*, from [`iOSApp/Resources/Acknowledgements`](iOSApp/Resources/Acknowledgements)).

| Component | License |
| --- | --- |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | MIT |
| [Swift Crypto](https://github.com/apple/swift-crypto) | Apache-2.0 |
| [SwiftASN1](https://github.com/apple/swift-asn1) | Apache-2.0 |

---

<sub>Folito is an independent app. KOReader and Readest are names of third-party projects, used only to describe compatibility; Folito is not affiliated with or endorsed by them. Apple, Apple Watch and iPhone are trademarks of Apple Inc.</sub>
