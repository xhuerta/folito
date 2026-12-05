# iPhone <-> Watch message schema

Transport: WatchConnectivity only (no App Groups / iCloud). Every dictionary carries `type`.
Values are property-list types (String/Int).

## Book transfer (`WCSession.transferFile`)
File: `<documentHash>.wrbook` = JSON-encoded `ProcessedBook`, compressed with LZFSE
(`(data as NSData).compressed(using: .lzfse)`; decode with `decompressed(using: .lzfse)`).

Metadata keys:
| key | type | meaning |
|---|---|---|
| `type` | String | `"book"` |
| `documentHash` | String | KOReader partial MD5 (identity, also the sync document id) |
| `title` | String | display title |
| `author` | String | authors joined by ", " |
| `size` | Int | compressed file size in bytes |
| `formatVersion` | Int | `ProcessedBook.formatVersion` |
| `cover` | Data (optional) | the book's cover as a JPEG for the watch's Library row: at most 108 px on the longer side and 6 KB (usually 2–4 KB). Omitted when the EPUB has no usable cover. The watch stores at most 64 KB. |

The watch should replace any existing book with the same `documentHash`.

### Images in the text

Issue #71. Image blocks (`Block.image`, `BlockImage`: picture id, pixel size, alt text) have empty text, so they add
no characters (percentages match KOReader's, which counts text) and no in-block offset points into one; their
XPointer names the element (`…/div/img`, no `text()` step). The pictures travel inside the same file, in
`ProcessedBook.images` (`BookImage`: id `i1`, `i2`, …, media type, pixel size, bytes as base64 in the JSON).
Both keys are optional: older books decode without them and older watch builds ignore them, so `formatVersion`
stays 1. On receipt the watch writes each picture to `Books/<hash>.images/<id>.img` and stores the book without
them, so opening a book never decodes its pictures; a book stored with its pictures by an older watch build is
split the same way the first time it is opened. Deleting the book removes the folder.

The iPhone prepares them at import (`EPUBParser`, `ImageIOImagePreparer`, `ImageLimits.watch` in ReaderCore):

| | |
|---|---|
| Longer side | at most 1248 px (3x the widest watch screen, 416 px): about 3x zoom in the viewer; never enlarged |
| Encoding | JPEG, quality 0.7, transparency flattened onto white |
| One picture | at most 350 KB; heavier ones are tried at 832 px (2x), then 624 px (1.5x), then left out |
| One book | at most 8 MB in all; past half of it the remaining pictures are sent at 832 px, past three quarters at 624 px; past the cap they are left out |

A picture left out (over the cap, SVG, damaged) keeps its block, which shows the alt text (or "Image"). Pictures are
kept in reading order, so a very heavily illustrated book keeps its first pictures. Measured on Project Gutenberg's
illustrated editions (pictures re-encoded at these settings): *Alice's Adventures in Wonderland* (#28885, 38
pictures) adds about 1.4 MB, #19033 (55 pictures) about 1.7 MB, against a few hundred KB for the text of a novel.
The heaviest case measured, the illustrated *Pride and Prejudice* (#1342, 24 MB EPUB, 164 pictures), would add 19
MB at 1248 px, 10 MB at 832 px and 6 MB at 624 px; with the cap it adds 8 MB and keeps 129 of its 164 pictures
(the last 35 show their descriptions).

Left out of the text altogether: images smaller than 48 px on their longer side (ornaments), rules (at most 24
px thick and six times longer), images with `role="presentation"` or `aria-hidden="true"`, images with an empty
`alt` outside a link up to 320 px (larger ones are kept: many converters write `alt=""` on every picture), files
missing from the archive without an alt text, and the cover (the declared cover everywhere; a cover guessed from
the first page only at the very start of the book). Images inside footnotes stay out (a note opens as text).

On the watch a picture is decoded with ImageIO at the size it is drawn (a thumbnail, never the full bitmap), only
for image blocks within 8 blocks of the reading position, with a cache of 6 decoded pictures that is emptied when
the reader closes; the viewer decodes the one it shows at up to 3x the screen.

**Transfer progress (iPhone only).** While a book or dictionary transfer is outstanding, `PhoneConnectivity`
reads `WCSessionFileTransfer.progress.fractionCompleted` of each one four times a second on the main queue (a
timer that runs only while something is in flight) and publishes a row state only when it changes
(`WatchTransferTracker`, `WatchTransferProgress`): *Sending… 45%* while the fraction grows, *Waiting for Apple
Watch* (with "Keep your Apple Watch nearby and unlocked.") when it is still at 0 % while the watch is not
reachable or after 4 s, or has not grown for 20 s. watchOS schedules transfers itself, so a waiting transfer is
not an error. Transfers found in `outstandingFileTransfers` after a relaunch are tracked again. A transfer that
ends with an error (not cancelled by the app) shows *Couldn’t Send to Apple Watch* until it is sent again.
VoiceOver reads the percentage in 5 % steps. The watch cannot show incoming progress: watchOS hands a file to
the app only once it has been received completely.

**Covers of books already on the watch** (`WCSession.transferUserInfo`):
`{ "type": "book_cover", "documentHash": "<hash>", "cover": <JPEG Data> }`. Sent once when a book imported before
covers existed gains its cover on the phone (lazy fill from the kept EPUB). If it is lost, the next resend of the
book carries the cover anyway.

## Settings (`WCSession.updateApplicationContext`)
Latest-state semantics: only the newest settings matter, and a watch app installed later still receives
them (`session.receivedApplicationContext`, applied on activation).

**The settings context never carries credentials.** WatchConnectivity keeps the latest application context on
disk on both devices, outside the Keychain, for as long as the apps are installed. Credentials travel in their
own message (next section).

| key | type |
|---|---|
| `type` | `"settings"` |
| `settingsVersion` | Int, `1`. A watch ignores the sync keys of a payload with a higher version. |
| `sync_cleared` | Bool `true`, only while sync is turned off on the phone (see "Cleared state") |
| `settingsStamp` | Int, time of the turn-off; only with `sync_cleared` |
| `typography` | String, JSON-encoded `ReaderTypography` (optional, see "Typography") |
| `typographyStamp` | Int, `ReaderTypography.stamp` (optional, same value as inside the JSON) |
| `readStatus` | String, JSON object of read status marks per book (optional, see "Read status") |
| `bookSync` | String, JSON object of per-book sync switches (optional, see "Per-book sync") |
| `readestLinked` | [String], document hashes linked to a Readest row (optional, see "Per-book sync") |
| `epubBooks` | [String], document hashes of the books imported from EPUB or KEPUB (optional, see "Per-book sync") |

The phone always publishes a context (at least `type` + `settingsVersion`); each `updateApplicationContext`
replaces the previous one.

## Sync credentials (`WCSession.transferUserInfo`)

| key | type |
|---|---|
| `type` | `"credentials"` |
| `settingsVersion` | Int, `1` |
| `sync_connector` | String, active connector id (`"kosync"`, `"readest"`, see [SYNC_CONNECTORS.md](SYNC_CONNECTORS.md)) |
| `sync_credentials` | String, JSON object `{storageKey: value}`: the connector's `watchCredentials(from:)`. KOSync: `kosync_server`, `kosync_user`, `kosync_key` (lowercase hex MD5 of the password, the protocol's `x-auth-key`). Readest: `readest_email`, `readest_session` (JSON session with access + refresh token). |
| `settingsStamp` | Int, Unix time of the user's Save / sign-in on the phone (required) |

The message is generic: any connector travels as `{sync_connector, sync_credentials}`; there are no
per-connector message types.

**No password crosses the link.** The watch only needs what it sends to the server. For KOSync that is
`md5(password)`, so the phone derives it (`KOSyncConnectorFactory.watchCredentials`) and the watch never sees or
stores the password. For Readest it is the session; the Readest password is never stored on either device. The
iPhone keeps the KOSync password in its own Keychain because its Sync form shows and re-uses the saved login
(edit the server, "Test Connection").

**Why `transferUserInfo`, and how it is made reliable.** A userInfo transfer is queued by the system, delivered
in the background even if the watch is unreachable at sign-in time, and removed from the queue once delivered;
on receipt the watch moves the credentials straight into its Keychain (each value under its storage key, plus
the active id under `sync_connector`) and keeps nothing else. So the secret is on disk outside the Keychain only
while a transfer is pending, not indefinitely as in the application context. A queue has no latest-state
semantics, so the watch acknowledges: its `library` report (below) carries the `settingsStamp` it last applied,
and on every `syncWatchState()` the phone sends the credentials message when that stamp is lower than the stamp
of its saved credentials (or the watch has not reported yet). This also covers:

- the watch app installed later: nothing is sent until it is installed; then its report (stamp 0) or
  `sessionWatchStateDidChange` triggers the send;
- the watch app reinstalled: its `UserDefaults` are gone, it reports stamp 0 and gets the credentials again;
- no duplicates piling up: the phone never queues a second message with the same stamp, cancels queued messages
  with another stamp (and all of them when sync is turned off), and does not resend for 60 s after a delivery,
  the time the watch needs to apply it and report back. A duplicate that does arrive is ignored by its stamp.

Applying credentials first removes every connector's keys from the watch Keychain, so switching service never
leaves stale credentials (and the watch drops queued positions recorded for the old service).

**Readest sessions.** The phone signs in and sends the session; from then on the watch is the only device
that refreshes it (Supabase refresh tokens rotate and are single use) and saves rotated tokens in its own
Keychain. Because resends reuse the stamp, the phone's older copy never overwrites the watch's rotated one.
If the watch app is reinstalled, the resent session may already be rotated away; the watch then reports
"sign in again" and a new sign-in on the phone (new stamp) fixes it.

Sync is optional. With no credentials saved, no credentials message exists, and the watch makes no sync
requests and queues no progress.

**Cleared state.** "Turn off sync and remove credentials" (or "Sign Out" for Readest) on the phone deletes its
Keychain items, revokes a Readest session on the server (best effort), cancels any credentials message still
queued and publishes
`{ type: "settings", sync_cleared: true, settingsVersion: 1, settingsStamp: <clear time> }`
(plus typography as usual) in the settings context. The clear
stamp is `max(now, previous stamp + 1)`, so it is strictly newer than the last save. The watch, on a
`sync_cleared == true` context whose stamp passes the newer-than check, removes its Keychain
credentials, empties its pending-progress queue and hides all sync UI. The cleared marker stays in the context
(it is not a secret; same stamp, so it is applied once) until credentials are saved again; saving uses a stamp
newer than the clear, which re-provisions the watch. The watch can also remove its credentials locally
(Settings > Remove credentials); that does not notify the phone, and the phone does not resend because the
watch still reports the stamp it applied.

The phone does not rely on a single send at Save time. It re-runs `syncWatchState()` (settings, credentials,
unsent books) on: session activation, `sessionWatchStateDidChange` (e.g. `isWatchAppInstalled` becoming true),
`sessionReachabilityDidChange` to reachable, app foreground, and every `library` report from the watch.
Nothing is sent until the session is activated, paired and the watch app is installed; books stay
`sentToWatch == false` meanwhile and go out on the next trigger.

`settingsStamp` orders the two channels: the watch applies a credentials message or a cleared context only when
its stamp is strictly newer than the last one applied, and ignores one without a stamp. So a "Reset" on the
watch is not undone by a resend, and a turn-off that arrives after newer credentials (or the reverse) cannot
win; saving again on the phone (new stamp) re-provisions the watch.

Both sides store credentials in their own Keychain (`kSecClassGenericPassword`, no access group,
`kSecAttrAccessibleAfterFirstUnlock` on the watch so background sync works).
The watch generates its own `device_id` UUID; it is never sent from the phone.

## Delete (`WCSession.transferUserInfo`)
`{ "type": "delete_book", "documentHash": "<hash>" }` — watch removes the book (and local progress).

## Book deleted on the watch (watch -> phone)
`{ "type": "book_removed", "documentHash": "<hash>", "watchID": "<installation id>" }`, sent when the user deletes
a book in the watch UI (not for a phone `delete_book`). With `sendMessage` when the phone is reachable, so the
iPhone Library updates at once, and with `transferUserInfo` (queued, guaranteed) when it is not or the message
fails. The watch also lists the hash in the `removed` key of its `library` report (below) until the book is
stored there again, so the phone learns it even if the report arrives first.

The phone marks the entry "Removed on Apple Watch" (`LibraryEntry.removedOnWatch` = the `watchID`, persisted in
`library.json`) and stops sending it automatically. "Send to Apple Watch" on the row or in the book details
clears the mark and sends it; a finished transfer clears it too. Re-importing the EPUB creates a fresh entry, which
is sent automatically as usual.

Only these explicit signals set the mark: a book that is merely missing from the report (lost transfer,
reinstalled watch app) is still sent again. `watchID` is a UUID the watch app creates on first use and keeps in
its `UserDefaults`, so a reinstall, reset or re-pair yields a new one; a report with a different `watchID` clears
the marks set by the previous installation, and the new watch gets the whole library.

## Dictionary transfer (`WCSession.transferFile`)
File: a compact dictionary (`.folidict`, format in docs/DICTIONARIES.md), converted on the phone.

| key | type | meaning |
|---|---|---|
| `type` | String | `"dictionary"` |
| `dictionaryId` | String | catalog id, e.g. `readerdict-en` (also the file name on both devices) |
| `sha256` | String | lower-case hex SHA-256 of the file |
| `size` | Int64 | file size in bytes |

The watch moves the file out of the inbox, checks size and SHA-256 and that the footer opens, then replaces
any dictionary with the same id. A file that fails the checks is dropped; the phone resends whatever the
watch does not list. A newly installed or updated dictionary is sent right away; a transfer of the same id
still in flight is cancelled first.

Delete (`transferUserInfo`): `{ "type": "delete_dictionary", "dictionaryId": "<id>" }`. Dictionaries are
managed on the phone only; the watch lists them read-only.

## Library report (watch -> phone, `WCSession.updateApplicationContext`)
`{ "type": "library", "hashes": ["<documentHash>", ...], "dictionaries": ["<dictionaryId>", ...], "settingsStamp": <Int>, "removed": ["<documentHash>", ...], "watchID": "<id>" }` — published
by the watch on activation, after every import/delete (books or dictionaries) and after applying sync settings.
`settingsStamp` is the stamp of the credentials or turn-off it last applied (0 = none); the phone uses it to
decide whether to send the credentials (see "Sync credentials"). For dictionaries the phone
waits for the first report and does not resend a file delivered in the last
10 minutes, which the watch may still be verifying. The phone reconciles `sentToWatch` with it (skipping transfers still in flight) and
sends whatever is missing, which covers a reinstalled watch app and transfers lost in transit. Books in
`removed` (deleted there by the user, at most 500, see "Book deleted on the watch") are marked and not sent; both
keys are absent from older watch apps. The phone also reads `receivedApplicationContext` on its own activation.

Optional key `timeRemaining`: `{ "<documentHash>": <seconds>, ... }`, the watch's estimate of the reading time
left in each book it has opened (`ReadingTimeRemaining.bookSeconds`, rounded to whole minutes), shown in the
iPhone library row. Absent until a book has been opened; the phone ignores invalid values. The watch also
publishes the report when the library list reappears (back from the reader).

Optional key `bookSync`: the per-book sync switches of the books stored on the watch (see "Per-book sync").

Optional key `progress`: `{ "<documentHash>": <Int percent 0...100>, ... }`, the percentage read of each book with a
reading position on the watch (whole percent, so small moves do not produce a new context), shown in the iPhone's
book details. A change of a book's percentage from the one last seen (`ReadingActivity.hasMoved`; a first report
counts from 0) also stamps the book's `lastReadAt` on the iPhone, which orders the Library's *Recently Read* sort
(#114); the same report again changes nothing.

## Typography (both directions, last writer wins)
`ReaderTypography` (ReaderCore) is a versioned, clamped, tolerant-decoding Codable: font family, size, line
spacing, margins, paragraph spacing, alignment, bold, heading scale, tracking, theme and `stamp`.
Unknown or out-of-range values decode to defaults, so differing app versions never fail to apply it.
Version 2 adds `matchSystemTextSize` (Bool, default false; version-1 JSON decodes with it off). The
iPhone has no control for it yet but preserves the value when it re-encodes the JSON.

Wire format: `typography` (JSON string) + `typographyStamp` (Int, Unix time of the last edit; every local
edit uses `max(now, previousStamp + 1)`, so edits within the same second still order).

- Phone -> watch: part of the `settings` context above. Sent only once the stamp is > 0 (the user changed
  something on some device); a never-edited phone does not overwrite the watch.
- Watch -> phone: the `library` context also carries `typography` / `typographyStamp`. Readers of that
  context must keep treating it as `library` (extra keys are ignored by `libraryHashes(from:)`).
- Merge rule on both sides: apply the incoming copy only if `incoming.stamp > local.stamp`; a tie keeps the
  local copy. That makes the phone's periodic resends idempotent: after the phone adopts a newer watch copy
  it resends the same stamp, which the watch ignores. A "Reset" on either side is a normal edit (default
  look, new stamp) and therefore propagates.

## Read status (both directions, last writer wins per book)

Issue #113. Each book may carry a `ReadStatusMark` (ReaderCore): `{"s": "<status>", "t": <ms since 1970>}`, status
`unread` / `reading` / `finished` / `abandoned` (Readest's values) or absent (no status). Both sides persist it in
their `library.json` entries (optional key `readStatus`, so older libraries decode unchanged).

Wire format: key `readStatus`, a JSON string `{"<documentHash>": {"s": …, "t": …}, …}` (`ReadStatusSync`).

- Phone -> watch: in the `settings` context, the marks of every book in the iPhone library that has one.
- Watch -> phone: in the `library` context, the marks of the books stored on the watch.
- Absent while no book has a mark; older apps ignore the key.
- Merge rule on both sides (`ReadStatusMerge.merge`): a book's incoming mark is taken only if its stamp is strictly
  newer; a tie keeps the local one, so resends are idempotent. Every local change stamps
  `max(now, previous + 1)` (`ReadStatusRules.nextStamp`).
- The watch never marks a book by itself. When the bottom of the book's last block comes on screen while reading
  (`ReadStatusRules.reachedEnd`; the reader saves the line at the top edge, so its percentage never reaches 100 %),
  it asks once per opening "Mark as Finished?" (`shouldOfferFinish`: not when the book opens at its end, not when it
  is already finished, not for books under `minimumOfferCharacters` = 10,000 characters, about ten screens:
  samples and excerpts reach their end in a few swipes). The reader menu has Mark as Finished / Mark as Unread at
  any time.
- The watch Library lists finished books after the others ("Finished" with a check mark instead of the
  percentage); the iPhone Library does the same and its filter menu can hide them.
- For books in Readest the iPhone also syncs the mark with the row's `reading_status` (docs/READEST_SYNC.md,
  "Reading status"). With KOReader Sync or no sync service the status stays between the two devices.

## Highlights (both directions, `WCSession.transferUserInfo`, issue #165)

Bookmarks stay on the watch; highlights are also shown on the iPhone (book details), so they travel over the
queued `transferUserInfo` channel, which survives the other app not running and keeps the order of messages.

- Message: `{"type": "highlights", "documentHash": "<hash>", "highlights": "<JSON string>"}` (`HighlightsWire`).
  The JSON is the book's whole `HighlightList` (`{"version": 1, "highlights": [...]}`), **tombstones included**:
  each highlight has `id` (UUID), `documentHash`, `start` / `end` (`BookPosition`, end exclusive),
  `startXPointer` / `endXPointer`, `text`, `chapterTitle`, `percentage`, `createdAt`, `updatedAt` and `deleted`.
  Entries of another book are dropped on decoding; an entry with an empty hash takes the message's.
- Watch -> phone: after every change in the reader (saved, deleted from the list or with a VoiceOver action).
- Phone -> watch: after a deletion in the book details (a tombstone).
- Merge rule on both sides (`HighlightList.merge`): per `id`, the copy with the newer `updatedAt` wins; on a tie
  a deletion wins. A deletion stamps `max(now, previous updatedAt + 1 ms)`. Resends are idempotent and an older
  copy never brings a deleted highlight back. Decoding is lenient: an unreadable entry is skipped, unknown keys
  are ignored, and only `id`, `start` and `end` are required.
- The watch merges only for books it stores (a deleted book's highlights are not recreated) and tells an open
  reader (`HighlightRelay.didMerge`). Deleting a book on either side, or *Settings › Reset* on the watch, drops its
  highlights there; nothing else is sent.
- Older apps ignore the message type.
- Readest (#70): the watch itself syncs a book's highlights (and bookmarks) with Readest's notes
  (docs/READEST_SYNC.md, "Notes"). Highlights that come from Readest are merged into the watch's store and sent to
  the iPhone with this same message, so the iPhone shows them like any other; nothing about notes goes from the
  iPhone to Readest.

## Per-book sync (issue #167)

Which books sync with the active service (rules in docs/SYNC_CONNECTORS.md, "Which books sync").

- `bookSync`, both directions, last writer wins per book: a JSON string `{"<documentHash>": {"on": false, "t": <ms
  since 1970>}, …}` (`BookSyncWire`, `BookSyncSwitch`), the "Sync Progress for This Book" switches. Phone -> watch
  in the `settings` context (every book in the iPhone library that has one, persisted in `library.json` as
  `syncSwitch`); watch -> phone in the `library` context (books stored on the watch; persisted in the watch's
  `UserDefaults`, `sync.bookSettings.v1`). Merge: `BookSyncSwitchMerge.merge`, a book's incoming switch is taken
  only if its stamp is strictly newer; every local change stamps `max(now, previous + 1)`. Absent while no book
  has one; a book without a switch is on. A missing or invalid value decodes as on.
- `readestLinked`, phone -> watch only, in the `settings` context: the document hashes of the local books linked
  to a Readest row. Present (possibly empty) only while Readest is the active service on the iPhone and its
  library listing is known (cache or refresh); the watch then skips every other book while Readest is active.
  **Absent means unknown**: the watch syncs every book, which is also how an older iPhone app behaves. The watch
  replaces its stored list with each settings context (only the settings context carries it; other messages do
  not touch it).
- `epubBooks` (#70), phone -> watch only, in the `settings` context: the document hashes of the library's books
  imported from EPUB or KEPUB (books imported before the format was recorded count as EPUB). Only these sync
  their bookmarks and highlights with Readest (their XPointers are KOReader's); the other formats sync their
  position by percentage only. **Absent means unknown** (an older iPhone app): the watch then syncs no notes. The
  watch replaces its stored list with each settings context, like `readestLinked`.
- The phone republishes the context after a refresh, upload or deletion in the Readest library, after a switch
  change and on every usual trigger (`syncWatchState()`); the watch publishes its library report after a switch
  change in the reader menu.
- When a book stops syncing, the watch drops its queued positions.

## Dictionary (watch only, no phone involvement)
The watch queries the network itself (Wi-Fi, or through the paired iPhone). Nothing about it crosses
WatchConnectivity.

