# Folito: privacy data map

Source of truth for what data leaves the device, to whom and why. The privacy policy and the App Store
"App Privacy" answers must match this file. Audited against the code (every `URLSession` use,
`UserDefaults`, Keychain, file and WatchConnectivity use). Re-audit when networking code changes.

Summary: the developer operates **no server** and receives **no data**. The App Store label still declares the
optional sync data (section 3). There is no analytics, advertising,
crash-reporting or third-party SDK, and no tracking. Network traffic goes only to (a) the progress-sync
service the user chooses and signs in to (a KOReader Sync server, or Readest Cloud; at most one at a time),
(b) the reader.dict website when the user downloads a dictionary on the iPhone, (c) Open Library when the user
asks the iPhone to look up missing book details (off by default; section 1b-bis), (d) an OPDS catalog the user
opens on the iPhone (section 1b-ter), and (e) Google, only after the user signs in to import books from Google
Drive on the iPhone (section 1b-quater; only in builds with a Google OAuth client). Word lookups are offline.

## 1. Network traffic (complete list)

Only the sync connectors, the dictionary download, the online book-details lookup, the OPDS catalog browser and the
Google Drive import use `URLSession`; the Google Drive sign-in also opens Google's pages in the system browser window
(`ASWebAuthenticationSession`); there are no other networking APIs (no WebKit,
no sockets, no Bonjour). Sync connectors are listed in `SyncConnectorRegistry.standard`
(`Packages/ReaderCore/Sources/ReaderCore/Sync/Connectors/SyncConnector.swift`).

### 1a. KOReader Sync (KOSync) server: user-supplied, optional

Code: `Packages/ReaderCore/Sources/ReaderCore/Sync/KOSync.swift` (`KOSyncClient`, `URLSession.shared`).
Used by the iPhone app (connection test in Settings) and by the watch app (progress sync). Neither app
creates accounts: the user registers with their server elsewhere (e.g. in KOReader), so `POST /users/create`
is never called (`KOSyncClient.createUser()` exists in ReaderCore only for protocol completeness and tests).

| Item | Sent | Notes |
|---|---|---|
| Server URL | n/a (destination) | Typed by the user. `https://` by default; plain `http://` only works for local-network hosts (ATS `NSAllowsLocalNetworking`: IP addresses, `*.local`, dotless names). |
| Username | yes, as header `x-auth-user` | Entered by the user. |
| Password | **no, never in clear.** Only its lowercase MD5 hex, header `x-auth-key` | This is the KOReader sync protocol's required auth key. |
| Book identifier | yes, `document` | KOReader "partial MD5" of the EPUB file (a hash, not the file, title or text). |
| Reading position | yes, `progress` (XPointer string) and `percentage` | Per book. |
| Device name / ID | yes, `device` = constant "Folito", `device_id` = random UUID generated on first launch and stored in UserDefaults | Not derived from hardware identifiers; not the advertising ID or vendor ID. |
| Timestamp | no | Server-assigned. |

Endpoints: `GET /users/auth`, `PUT /syncs/progress`, `GET /syncs/progress/{document}`.
Recipient: whichever server the user configured (self-hosted or a third-party KOSync-compatible service the
user chose). The developer is not a party. The server operator sees the user's IP address and the data above.
Sync is optional. Without a configured server, nothing is sent and nothing is queued. With one, the watch
queues unsent progress locally (UserDefaults) and retries; turning sync off on the iPhone removes the
credentials from both devices and drops the watch's queue.

### 1a-bis. Readest Cloud: optional, user's own Readest account

Code: `Packages/ReaderCore/Sources/ReaderCore/Sync/Readest/` (`ReadestAuth`, `ReadestSyncClient`,
`ReadestConnector`, `URLSession.shared`). Details: `docs/READEST_SYNC.md`. Used only when the user picks
**Readest** in Settings › Progress Sync and signs in with an existing Readest account (the app creates no
accounts). The iPhone signs in once; the watch then syncs and refreshes the session on its own.

| Recipient | Item | Sent | Notes |
|---|---|---|---|
| Supabase (Readest's auth provider), `https://vbsyxfusjjqdxkjqlysc.supabase.co/auth/v1/*` | Email and password | yes, once, at sign-in (iPhone), HTTPS | The password is **never stored**, on either device. |
| same | Refresh token | yes, when the session is refreshed (watch, about hourly while syncing) | |
| same | Public `apikey` | yes | Readest's public anon key, identical in every Readest client; not user data. |
| Readest, `https://web.readest.com/api/sync` | Access token | yes, `Authorization: Bearer` header | Identifies the user's Readest account. |
| same | Book identifiers | yes, `bookHash` (KOReader partial MD5 of the file) and `metaHash` (MD5 of title, authors and identifier) | Hashes; title, author and the file are not sent. Note that a metadata hash of a well-known book could be matched by someone who hashes the same metadata. |
| same | Reading position | yes, `xpointer` (paragraph XPointer), `progress` (`[paragraph number, paragraph count]`) and `updatedAt` (time the position was reached) | Per book. |
| same | Device name / ID | no | |
| Readest, `GET` / `POST https://web.readest.com/api/sync` (`notes`, watch) | Bookmarks and highlights of EPUB and KEPUB books (#70): `id`, `type`, `bookHash`, `metaHash`, `xpointer0`/`xpointer1` (positions), `text` (the highlighted passage, or the first words at a bookmark), `style`/`color` (fixed), `note` (empty), `createdAt`, `updatedAt`, `deletedAt` | yes, while Readest is the sync service and the book syncs; when the book is opened and, after a change, when it is closed | The passage text a user highlighted reaches Readest. Notes made in Readest (with their text, color and the user's note) are read back to the watch; only the position and passage are kept there. |
| Readest, `https://web.readest.com/api/sync?type=books` (iPhone Library) | Access token of the iPhone's own library session | yes | Reads the account's book list (titles, authors, hashes, upload state). |
| Readest, `https://web.readest.com/api/storage/download`, `list`, `stats` (iPhone) | File keys (`{user id}/Readest/Books/{book hash}/…`) | yes | Download of a cover or EPUB only when shown / tapped; storage usage in Settings. |
| Readest's storage (presigned URLs returned by the API) | The EPUB file | **only on explicit user action**: *Upload to Readest*, or the opt-in *Upload Imported Books Automatically* (off by default) | The original file as imported, and its cover as `cover.png` (taken from that file). Plus, in `POST /api/sync`, that book's row: `hash`, `metaHash`, `format`, `title`, `author`, `uploadedAt`. |
| Readest, `DELETE /api/storage/delete` + `POST /api/sync` (tombstone) | File keys, book row | only when the user confirms *Delete from Readest* | |
| Readest, `POST /api/sync` (`books` row, iPhone) | The book's row as Readest returned it, with `readingStatus` and `readingStatusUpdatedAt` changed | when the user marks a book in Readest as finished or unread (on the iPhone, or accepted on the watch and relayed by the iPhone), after reading that book's current row (`GET /api/sync?type=books&book=<hash>`); nothing is sent when Readest already has a newer or the same status | The read status the user chose and when; nothing that was not already in the row. |

Endpoints: `POST /auth/v1/token` (password and refresh grants), `POST /auth/v1/logout?scope=local` (sign out,
best effort), `GET /api/sync?type=configs&book=…&meta_hash=…`, `GET /api/sync?type=notes&book=…&meta_hash=…`
(watch), `POST /api/sync` (configs and notes from the watch; from the iPhone Library also `books` rows),
`GET /api/sync?type=books`, `/api/storage/upload|download|list|delete|stats` (iPhone only). No reading statistics
are sent. Recipient: Readest (the user's own account, governed by
Readest's privacy policy). The developer is not a party and receives nothing. At sign-in the iPhone signs in
twice: one session goes to the watch for sync, the other stays in the iPhone Keychain for the Library (see
`docs/READEST_SYNC.md`, "The iPhone's own session"). Signing out on the iPhone removes both sessions from both
devices and asks Supabase to revoke them.

### 1a-ter. When the watch asks the sync service for a position

**Per-book opt-out (issue #167).** Each book has a "Sync Progress for This Book" switch (iPhone book details, watch
reader menu; on by default, synced between the two devices only). While it is off, nothing about that book is
sent to any sync service: no position read or written (1a, 1a-bis), no background refresh, no read status written
to the Readest row, and any position still queued for it is dropped. With Readest, books that are not in the
user's Readest library are treated the same way automatically (nothing is sent for them until they are uploaded).

Both connectors (1a, 1a-bis) read a book's position with the same single GET (`GET /syncs/progress/{document}`
or `GET /api/sync?type=configs&book=…&meta_hash=…`), carrying only what is listed above. The watch asks:
when a book is opened (the "Continue where you left off?" check), on *Go to Synced Position*, and, for the one
book the complications show, at app launch, when the app comes to the foreground and in watchOS background
refresh (at most a few times per hour, as the system allows; one request each). Nothing is asked while sync
is off, and never for a book that does not sync (its "Sync Progress for This Book" switch is off, or, with Readest,
it is not in the user's Readest library; issue #167). The answer is kept on the watch only (section 2) so the complications and the Library can show a
newer position read on another device; the position is never forwarded anywhere.

### 1b. Dictionary downloads (iPhone only, on user action only)

Code: `iOSApp/Dictionaries/DictionaryManager.swift` (`FileDownload`, ephemeral `URLSession`: no cookies, no
persistent cache). Triggered only when the user taps *Download*, *Update* or *Download Again* in
*Settings › Dictionaries*, plus a HEAD request per installed dictionary while that screen is open (update check).
**Word lookups make no network request**: they run on the watch against the installed files
(`OfflineDictionaryService`, docs/DICTIONARIES.md). The watch app has no dictionary networking at all.

| Recipient | Request | Data sent |
|---|---|---|
| reader.dict, `https://www.reader-dict.com/file/{lang}/dict-{lang}-{lang}-noetym.zip` | HTTPS GET (download), HTTPS HEAD (update check) | The file URL (reveals the chosen dictionary language), `User-Agent: Folito/1.0 (https://github.com/xhuerta/folito; dictionary download)`, plus the IP address inherent to any request. |

Not sent: any looked-up word, book title, author, text, position, account data or device ID.

### 1b-bis. Online book details from Open Library (iPhone only, opt-in or on user action)

Code: `Packages/ReaderCore/Sources/ReaderCore/OnlineMetadata/` (`OpenLibraryAPI`, `OpenLibraryClient`,
`URLSessionMetadataTransport`: ephemeral `URLSession`, no cookies, no disk cache) and `iOSApp/Library/OnlineMetadata.swift`.
Details: `docs/ONLINE_METADATA.md`. Runs only when the user (a) taps *Find Details Online* on a book, (b) turns on
*Settings › Book Details › Find Missing Details Online* (**off by default**; then each book imported afterwards
without a cover or description is looked up once), or (c) taps *Look Up Missing Details Now*. The watch never
does it. It is not part of sync or of any Readest request.

| Recipient | Request | Data sent |
|---|---|---|
| Open Library (Internet Archive), `https://openlibrary.org/api/books`, `/search.json`, `/books/OL…M.json`, `/works/OL…W.json` | HTTPS GET | The book's **ISBN** (normalised to ISBN-13, plus the ISBN-10 when the EPUB has one); without an ISBN, or when Open Library does not know it, the book's **title and first author**; for a description, the Open Library key of the match. `User-Agent: Folito/1.0 (https://folito.app; book details lookup)`, plus the IP address inherent to any request. |
| Open Library covers, `https://covers.openlibrary.org/b/id/{id}-L.jpg?default=false` (redirects to `archive.org` hosts) | HTTPS GET | The cover id of the match; same User-Agent and IP address. |

Not sent: anything about the user, any account, device identifier, reading position or progress, the book file or
its text, or anything about other books in the library. Requests are sequential and at least a second apart.
Received data is stored on the iPhone only (section 2). The developer is not a party and receives nothing; Open
Library handles the request under the Internet Archive's policy (<https://archive.org/about/terms>).

### 1b-ter. OPDS catalogs (iPhone only, on user action only)

Code: `Packages/ReaderCore/Sources/ReaderCore/OPDS/` (`OPDSClient`, `URLSessionOPDSTransport`: ephemeral
`URLSession`, no cookies, no disk cache, no credential storage; `OPDSAuth.swift`: sign-in policy) and
`iOSApp/Library/CatalogStore.swift`. Details:
`docs/OPDS.md`. *Library › + › Catalogs* lists two presets (Standard Ebooks' new releases feed,
`https://standardebooks.org/feeds/atom/new-releases`, and Project Gutenberg, `https://www.gutenberg.org/ebooks.opds/`)
and the catalogs the user added by address. **Listing them contacts nothing.** A request is made only when the user
opens a catalog or one of its sections, taps *Load More*, submits a search (#161), adds or edits a catalog (its
address, and the sign-in if one was entered, is read once to check it), or taps *Download* on a book. The watch never
does it.

| Recipient | Request | Data sent |
|---|---|---|
| The catalog the user opened (a preset, or the server at the address the user typed) | HTTPS GET (plain `http://` only for local-network hosts, as for KOSync) | The address of the page, `User-Agent: Folito/1.0 (https://folito.app; OPDS catalog browser)` and an `Accept` header, plus the IP address inherent to any request. |
| A self-hosted catalog the user added **with a sign-in** (Calibre, Calibre-Web, Komga, ...) | HTTPS GET only | As above, plus `Authorization: Basic` with the user name and password the user entered for that server. |
| Hosts the catalog links to for covers and EPUB files (e.g. `standardebooks.org`, `www.gutenberg.org`) | HTTPS GET | The address the catalog gave; same User-Agent and IP address. The sign-in only if that host is the catalog's own server (same scheme, host and port). |

**Search (#161).** On a page whose feed offers OpenSearch, the terms the user submits are sent, percent-encoded in
the search address, to the catalog: first its OpenSearch description is read (once per launch), then the results
page and, on *Load More*, the next ones. Nothing is sent while typing; the terms are not stored. The sign-in rules
below apply unchanged (a template on another host or on plain http gets no `Authorization`).

**Sign-in (#160).** Optional, per server (scheme, host and port), for catalogs the user added. The user name and
password are sent only as HTTP Basic auth, only to that server, and only over `https://`: the client attaches them
only to requests for the same `https` origin (`OPDSSignInPolicy.mayAuthorize`), a redirect to another host, port or
to `http://` drops the header (`OPDSSignInPolicy.redirected`), and a sign-in for a plain-`http://` catalog is
refused before anything is sent (no "accept the risk" option: Basic auth is only Base64, readable by anyone on the
network). TLS is validated by the system; there is no trust override. A 401 answer is shown as "needs a sign-in"
(with *Sign In…* for an added https catalog); nothing is retried automatically with other credentials.

Not sent: cookies, credentials other than that sign-in (addresses with a user name or password in them are refused),
anything about the user, the library, other catalogs, reading positions or the device.
A downloaded EPUB goes through the normal import (and to the watch); the catalog learns only that the file was
downloaded. Covers are kept in memory while the app runs, not on disk. The developer is not a party and receives
nothing; each catalog handles requests under its own policy.

### 1b-quater. Google Drive import (iPhone only, on user action only, #163)

Code: `Packages/ReaderCore/Sources/ReaderCore/GoogleDrive/` (`GoogleOAuth`, `GoogleDriveClient`, an ephemeral
`URLSession`: no cookies, no cache, no credential storage) and `iOSApp/Library/GoogleDriveStore.swift`. Details:
`docs/GOOGLE_DRIVE.md`. Only in builds whose configuration has a Google OAuth client ID (`WR_GOOGLE_CLIENT_ID`);
otherwise the feature is absent and nothing below happens. Nothing is contacted when the app starts or the Google
Drive screen opens.

| Recipient | When | Data sent |
|---|---|---|
| Google sign-in and file picker, `accounts.google.com` (and the Google pages it loads), in the system browser window (`ASWebAuthenticationSession`, shares Safari's Google sign-in) | The user taps *Choose Books in Google Drive…* | The OAuth request: Folito's client ID, the redirect URI, the scope `drive.file`, a PKCE challenge and a random state, Picker options (multiple files, book MIME types). The user signs in and picks files on Google's own pages; Folito never sees the Google password. Google redirects back with an authorization code and the ids of the picked files. |
| `oauth2.googleapis.com` | Right after the redirect; when the access token has expired (about hourly, only while the user uses the feature); on *Sign Out* | `/token`: the code and PKCE verifier, or the refresh token, with the client ID (no client secret). `/revoke`: the refresh token. |
| `www.googleapis.com` (Drive API v3) | For each picked file; on *Update*; on *Check for Updates* | `Authorization: Bearer` access token. `files/{id}?fields=id,name,mimeType,modifiedTime,size` (metadata) and `files/{id}?alt=media` (contents, only for files that are imported or updated). Only ids of files the user picked. |

Scope: only `https://www.googleapis.com/auth/drive.file`, so Google gives Folito access to the files the user picks
and nothing else (not the rest of Drive, not the account's email or profile). **Nothing is uploaded** and nothing
in Drive is changed. A downloaded file goes through the normal import (and to the watch); Drive is not told
anything about the library. There is no background polling. The tokens (access and refresh token, expiry, scope)
are kept in the iPhone Keychain only (section 2); the bookkeeping (Drive file id, name, `modifiedTime`, size, the
library book id, import date) in UserDefaults. *Sign Out of Google Drive* revokes the refresh token at Google
(best effort) and deletes both; the imported books stay. The developer is not a party: requests go from the
iPhone straight to Google, under Google's policy. Not sent: anything about the library, other books, reading
positions, the device or other apps.

### 1c. Not network, but data movement to document

- iPhone to Apple Watch (WatchConnectivity, local to the user's paired devices, handled by Apple's frameworks):
  processed books, converted dictionaries, reading typography settings, and the active sync connector's
  credentials so the watch can sync on its own (see `docs/WATCH_CONNECTIVITY.md`): for KOSync the server URL,
  username and the MD5 auth key of the password (never the password itself), for Readest the account email
  and the session (access + refresh token, never the password). They travel only between the user's own
  paired devices, as a one-off queued message (`transferUserInfo`) that the watch moves into its Keychain on
  receipt; they are never put in the application context, which the system keeps on disk outside the Keychain.
  Until the watch has received that message, the system holds it in its WatchConnectivity transfer queue on the
  iPhone. Books carry a small JPEG of their cover (taken from the EPUB, or the Open Library cover the
  user accepted for a book whose EPUB has none) when they have one, and the pictures of their text, resized on
  the iPhone (#71; nothing about them leaves the two devices).
- Apple Watch to iPhone (same channel, the `library` report): the hashes of the books and dictionaries on the
  watch, the watch's typography, the estimated reading time left per book (seconds, rounded to whole
  minutes) and the percentage read of each book opened on the watch, shown in the iPhone library and book details. The learned reading speed itself never leaves the watch.
- No iCloud, CloudKit, Keychain access groups or app groups are used.

## 2. Data stored on device only

| Data | Where | Notes |
|---|---|---|
| Active sync service id | iPhone: UserDefaults (`sync.connector`); watch: Keychain (`sync_connector`) | |
| KOSync server URL, username, password | iPhone Keychain (no access groups) | The password never leaves the iPhone; only its MD5 auth key does (1a/1c). |
| KOSync server URL, username, MD5 auth key | Watch Keychain (no access groups) | The watch never receives or stores the password. |
| Readest email and session (access + refresh token) | Keychain (iPhone and watch; the watch updates its copy when the session is refreshed) | No password. Removed on Sign Out. |
| Readest library session (access + refresh token) | iPhone Keychain only (`readest_library_session`) | Never sent to the watch. Removed and revoked on Sign Out. |
| Library (processed books and, on the iPhone, the original EPUB) | `Application Support/Folito/Books` (iPhone), watch app's Application Support (processed books only) | Files the user imports or downloads from Readest. Uploaded only as described in 1a-bis. |
| Pictures in the text of local books (#71), resized for the watch | iPhone: inside the converted book (`<hash>.wrbook`); watch: `Books/<hash>.images/` | Taken from the EPUB at import, resized on the iPhone, sent to the watch with the book (WatchConnectivity). Never sent anywhere else. Removed with the book. |
| Covers and book details of local books (description, series, publisher, year, language, ISBN) | iPhone: `Application Support/Folito/Books/<hash>.cover.jpg` and `<hash>.watch.jpg`, details in `library.json`; watch: `Books/<hash>.cover.jpg` | Read from the EPUB at import. Removed with the book. |
| Online book details (cover, description, year, publisher, subjects from Open Library; the Open Library record key; when the background lookup last tried the book) | iPhone: the same cover files, `online` / `onlineLookupAt` in `library.json`; the watch gets only the cover thumbnail | Only what the user accepted (or the opt-in background lookup applied), only for fields the EPUB lacks; the EPUB file is never changed. *Remove Online Details* deletes them. Removed with the book. |
| "Find Missing Details Online" | UserDefaults (`onlineMetadata.autoLookup`) | Off by default. |
| Catalogs the user added (name, address) | iPhone: UserDefaults (`catalogs.custom`) | Never leaves the iPhone. Removed with *Remove* in Catalogs. No user name or password is stored here. |
| Catalog sign-ins (user name and password, per server) | iPhone Keychain only: service `com.xlahuerta.folito.opds`, account `https://host:port`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, not synchronizable | Sent only to that server over https (1b-ter). Never in UserDefaults, files, logs, iCloud Keychain or the watch; *ThisDeviceOnly* items are not restored onto another device from a backup. In memory while the app runs (`OPDSCredentialVault`). Deleted with *Remove Sign-In* or when the last catalog on that server is removed. |
| Google Drive sign-in (access token, refresh token, expiry, scope; #163) | iPhone Keychain only: service `com.xlahuerta.folito.google`, account `tokens`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, not synchronizable | Sent only to Google (1b-quater). Never in UserDefaults, files, logs, iCloud Keychain or the watch. Deleted by *Sign Out of Google Drive*, or when Google refuses the refresh token. |
| Google Drive bookkeeping (per imported Drive file: file id, name, `modifiedTime`, size, library book id, import date) | iPhone: UserDefaults (`googleDrive.ledger`) | Never leaves the iPhone. Recognizes a file picked again (already in the library, or changed: *Update*). Deleted by *Sign Out of Google Drive*; records of deleted books are dropped. |
| Readest book list and covers (cache) | iPhone: `Application Support/Folito/readest-library.json`, `Caches/ReadestCovers` | So the Library can show Readest books offline. Removed on Sign Out. |
| "Upload Imported Books Automatically", Library filter | UserDefaults | Off / All by default. |
| Reading position, typography, device UUID, pending sync queue | UserDefaults | |
| App Store rating prompt (#151): first launch date, days with reading progress, last whole percent per book hash as reported by the watch, date and app version of the last prompt | iPhone: UserDefaults (`reviewPrompt.state`) | Never leaves the iPhone; only decides when to show the system rating prompt (`ReviewPromptPolicy`). |
| Complication snapshot (book id, title, chapter title, percentage, minutes left in the chapter when *Show Time Remaining* is on) | watch: App Group UserDefaults (`group.<bundle id>`, key `complication.snapshot`), shared only with the watch app's own widget extension | Written by the watch app, read by the complications. Never leaves the watch. Cleared when the book is deleted or on Settings › Reset. |
| Newer synced position, declined offer and sync identity per book (#132) | Watch: UserDefaults (`sync.synced.v1`: the remote position found ahead of the local one; `sync.declined.v1`: the XPointer, CFI, percentage and time of a remote position the user chose *Stay Here* for; `sync.identity.v1`: the book's hashes, title and authors used to ask the service; `complication.localSnapshot`: the reader's own complication snapshot) | Never leaves the watch. The synced positions are cleared when sync is turned off; all of it per book when the book is deleted, and on *Settings › Reset*. |
| Siri / Shortcuts (App Intents, #68): *Continue Reading* donations, book titles and authors offered to the *Open Book* intent | Watch: the system's own App Intents store (on device) | The app donates *Continue Reading* when a book is opened, so Smart Stack and Siri suggestions can learn when to offer it, and gives Siri the library's titles and authors to match "Open *title* in Folito". Read from the watch's own library index and complication snapshot; nothing is sent to a server by the app. |
| "Sync Progress for This Book" switch per book, and the hashes of the books linked to a Readest row (#167) | iPhone: `syncSwitch` in `library.json`; watch: UserDefaults (`sync.bookSettings.v1`) | Travels only between the iPhone and the watch (WatchConnectivity); never sent to a server. Decides which books are synced at all. |
| Learned reading speed and estimated time left per book | Watch: UserDefaults (`reading.speed`, `reading.timeRemaining`) | Computed on the watch from the time spent per page; used only to show "time left" (in the reader, the iPhone library and the complications). Cleared by *Settings › Reset* (and per book when the book is deleted). |
| Offline dictionaries | `Application Support/Folito/Dictionaries` (iPhone and watch) | Downloaded/converted files; deleted from *Settings › Dictionaries* on the iPhone (removes them from the watch too). Download validators (ETag) and checksums in UserDefaults. |

## 3. Privacy manifest declarations (`iOSApp/PrivacyInfo.xcprivacy`, `WatchApp/PrivacyInfo.xcprivacy`, `WatchWidgets/PrivacyInfo.xcprivacy`)

- `NSPrivacyTracking` = false, `NSPrivacyTrackingDomains` = empty. The app does not track.
- Required-reason APIs actually used: **UserDefaults** only, reason `CA92.1` (read/write the app's own
  preferences, not shared with other apps). The watch app and its widget extension also declare `1C8F.1`
  (the complication snapshot in their shared App Group); the extension collects no data types. Audited and **not used**: file timestamp APIs (`creationDate`,
  `modificationDate`, `stat`, `getattrlist`...; the code only copies, writes and deletes files), disk space
  APIs, system boot time (`systemUptime`, `mach_absolute_time`), active keyboard APIs. Re-check if code that
  uses these is added.
- Collected data types (owner decision, see `docs/appstore/APP_PRIVACY.md`): **Email Address**, **User ID**,
  **Device ID** and **Other User Content**, each linked to the user, not used for tracking, purpose App
  Functionality. Both manifests declare the same set.
  Rationale: Apple defines "collect" as data transmitted off device to the developer or its third-party partners.
  Sync data (username or Readest email, book hashes, reading position, device UUID) goes only to a service the
  user chooses and signs in to with their own account (a KOSync server, or Readest Cloud), never to the
  developer, so a strict reading would declare nothing. It is declared anyway (conservative reading) so the label
  cannot look inconsistent with a visible email/password sign-in. Because those services store it per account,
  it is declared **linked**. Not declared: the password hash and session tokens (credentials, not a listed data
  type), the IP address (inherent to any request), and dictionary downloads from reader.dict, which send no user
  data beyond the request itself. Lookups are on device. (Before the offline dictionaries, looked-up words went
  to Wiktionary / dictionaryapi.dev and were declared as Search History.) The Open Library lookup (1b-bis) is not
  collection either: the ISBN or title and author goes to Open Library only to answer that request in real time,
  the developer never receives it, and Open Library is not a partner of the developer (no SDK, no agreement); see
  `docs/appstore/APP_PRIVACY.md`, "Online book details". No data type, tracking domain or manifest entry is added.
  The same holds for OPDS catalogs (1b-ter): the request names only a page or file of a catalog the user chose,
  goes to that catalog and not to the developer, and carries no user data; nothing is declared for it. A catalog
  sign-in is a credential for the user's own server, sent only to it and never to the developer; it is not
  collected either. The Google Drive import (1b-quater) is not collection either: the iPhone talks to Google
  directly with the user's own Google account, only to read files the user picked, and the developer receives
  nothing (no server, no SDK); the OAuth tokens are credentials. Nothing is declared for it.

| Declared type | What it is in Folito | Sent to |
|---|---|---|
| Contact Info › Email Address | Readest account email | Readest's Supabase auth, once at sign-in (iPhone) |
| Identifiers › User ID | KOSync username; the Readest account (via its access token) | the KOSync server; Readest |
| Identifiers › Device ID | random UUID generated on first launch | the KOSync server only |
| User Content › Other User Content | book hashes and reading positions; with Readest also the EPUB files the user uploads and their title/author | the KOSync server or Readest |

## 4. App Store Connect "App Privacy" answers

Final answers and click-through: `docs/appstore/APP_PRIVACY.md`. In short: data collected (the four types
above), all linked to the user, all App Functionality only, no tracking. Privacy policy URL:
`https://folito.app/privacy.html` (translations under `/<lang>/`).

## 5. Items needing owner verification

1. The download User-Agent contains the GitHub project URL; replace it with a real contact URL/email if the repo moves.
   The Open Library User-Agent names https://folito.app; Open Library's etiquette also suggests an email address.
2. Local network permission: iOS shows a prompt the first time the app contacts a LAN address
   (`NSLocalNetworkUsageDescription`, localised en/es, in the iOS and watch Info.plists).
