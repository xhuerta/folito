# Readest Cloud progress sync

Folito can sync reading positions with **Readest Cloud**, the sync service of the
[Readest](https://github.com/readest/readest) apps and of `readest.koplugin`, the Readest plugin for KOReader
(for example on a Kobo). It is one connector of the generic connector system
(see [SYNC_CONNECTORS.md](SYNC_CONNECTORS.md)); this file records the Readest specifics.

Research date: 2026-10-29, against readest/readest `main` at `2f260ee`. Everything below was read from the
open-source code, not invented; file paths are relative to that repository.

## Sources

| What | File |
|---|---|
| Auth endpoints | `apps/readest.koplugin/supabase-auth-api.json`, `readest_supabaseauth.lua`, `readest_syncauth.lua` |
| Sync endpoints | `apps/readest.koplugin/readest-sync-api.json`, `readest_syncclient.lua` |
| Progress push / pull | `apps/readest.koplugin/readest_syncconfig.lua`, `docs/progress-sync.md` |
| Server merge rules | `apps/readest-app/src/pages/api/sync.ts` (`GET`, `POST`), `src/utils/transform.ts` |
| Token check on the server | `apps/readest-app/src/utils/access.ts` (`validateUserAndToken`) |
| How the Readest app applies progress | `apps/readest-app/src/app/reader/hooks/useProgressSync.ts`, `src/utils/xcfi.ts` |
| Book identity | `apps/readest-app/src/utils/md5.ts` (`partialMD5`), `src/utils/book.ts` (`getMetadataHashInfo`) |
| Row shapes | `apps/readest-app/src/types/records.ts` (`DBBookConfig`), `src/libs/sync.ts` |

## Authentication

- **Supabase GoTrue, email + password.** `POST https://vbsyxfusjjqdxkjqlysc.supabase.co/auth/v1/token?grant_type=password`
  with JSON `{email, password}` and header `apikey: <anon key>`. The koplugin also offers e-mail OTP
  (`sign_in_otp` / `verify_otp`); the Readest apps add OAuth (Google, Apple, GitHub...) through Supabase's
  hosted flow. Folito implements only email + password: OAuth would need Readest's registered redirect URLs,
  which a third-party app cannot use, and OTP adds a second screen for little gain.
- **Anon key.** A JWT with `role: anon` for project `vbsyxfusjjqdxkjqlysc`, valid until 2049, shipped
  base64-encoded in `main.lua` (`SUPABAE_ANON_KEY_BASE64`) and in every Readest client. It is public by
  design (Supabase row-level security protects the data); it is not a secret. It is sent only to the auth
  endpoints. No other secret is involved.
- **Response.** `{access_token, token_type: "bearer", expires_in, expires_at, refresh_token, user: {id, email, ...}}`.
  Supabase's default lifetime, also the value in the koplugin's test fixtures, is `expires_in = 3600` (one
  hour); clients must read `expires_in` rather than assume it.
- **Refresh.** `POST .../auth/v1/token?grant_type=refresh_token` with `{refresh_token}`. Refresh tokens
  **rotate and are single use**: reusing an old one fails (400 `refresh_token_already_used`) and, outside
  Supabase's short reuse interval, revokes the session. The koplugin refreshes when less than
  `max(60 s, expires_in / 2)` remains, tracks expiry on the local clock (`now + expires_in`), shares one
  in-flight refresh between concurrent requests, and on a rejected refresh stops syncing until the user signs
  in again (it keeps the account). Folito does the same (`ReadestAuth`).
- **Sign-out.** `POST .../auth/v1/logout` with the bearer token. Without a `scope` Supabase signs out every
  session of the user, so Folito sends `?scope=local` (this session only). Best effort: an expired access
  token cannot revoke anything, and the session then simply expires.
- **Server-side token check.** `/api/*` routes verify the bearer JWT with `supabase.auth.getClaims` and
  require `role == "authenticated"`. A bad or expired token gets **403** `{"error":"Not authenticated"}` (not
  401). Other 403s exist (quota, permission), so only that body means "refresh and retry once".

### Who refreshes the session

Only one device may refresh a session (rotation). In Folito the **watch owns the session**: the iPhone signs
in, stores the session in its Keychain only to resend it over WatchConnectivity, and never refreshes it (its
"Test Connection" button is hidden for Readest because the sign-in already checks the password). The watch
refreshes and stores rotated tokens in its own Keychain. Signing in again on the iPhone creates a new
session (new settings stamp) and revokes the previous one. The password is never stored on either device.

## Sync API

Base URL `https://web.readest.com/api`. Every request: `Authorization: Bearer <access_token>`,
`Accept: application/json`, `Content-Type: application/json` for bodies. No `apikey` header.

### Pull: `GET /sync?since=0&type=configs&book=<book_hash>&meta_hash=<meta_hash>`

`since` (epoch ms, required) filters on `updated_at > since OR deleted_at > since`; the koplugin always
passes `0` for a book. With both `book` and `meta_hash` the server returns rows matching **either**, so the
answer can include configs of sibling copies (same metadata, different file). Response:

```json
{"books": [], "notes": [], "statBooks": [], "statPages": [],
 "configs": [{"user_id": "…", "book_hash": "5d41…", "meta_hash": "7d79…",
              "location": "epubcfi(/6/24!/4/2/1:0)", "xpointer": "/body/DocFragment[12]/body/div/p[3]/text().42",
              "progress": "[120,300]", "rsvp_position": null, "search_config": null, "view_settings": null,
              "created_at": "2026-10-01T08:00:00.000Z", "updated_at": "2026-10-29T13:53:43.877Z", "deleted_at": null}]}
```

`progress` is a JSON **string** in `book_configs` (an array in `books`).

### Push: `POST /sync`

```json
{"books": [], "notes": [],
 "configs": [{"bookHash": "5d41…", "metaHash": "7d79…", "progress": [120, 300],
              "xpointer": "/body/DocFragment[12]/body/div/p[3]/text().42", "updatedAt": 1761000000123}]}
```

Exactly what the koplugin sends (`SyncConfig:getCurrentBookConfig`). The server (`upsertRecords`) looks up the
row by `(user_id, book_hash)`:

- no row: insert, with `updated_at` = **server time**;
- row exists: update only when the client's `updatedAt` is **strictly newer** than the stored `updated_at`
  (last writer wins; a tie keeps the server row); otherwise the server row is kept untouched;
- PostgREST upserts only the columns sent, so a push without `location` leaves the Readest app's CFI as is.

The response lists the authoritative rows (`{"books": [], "configs": [...], "notes": []}`). As a side effect
the server copies `progress` and `updated_at` onto the `books` row (library view of other devices) when it is
older.

Other change types exist on the same endpoint (`books`, `notes` = highlights/bookmarks, `statBooks`,
`statPages` = reading statistics, plus `/storage/*` for files). Progress sync uses only `configs`; the iPhone
Library also uses `books` and `/storage/*` (next section); the watch syncs bookmarks and highlights with `notes`
(section "Notes").

### Rate limits

Neither the terms nor the code document per-user rate limits for `/api/sync`; Supabase's auth endpoints have
their own limits (sign-in and refresh attempts per IP), answered with 429. Folito treats 429 as transient
(backoff), never signs in automatically, refreshes at most once per hour per session, and pushes at most once
per ~60 s while reading (debounced), on leaving a book and on going to background, which is less traffic than
the koplugin's 30 s debounce.

## Library and files (iPhone Library)

Research date: 2026-11-04, against readest/readest `main` at `c467307`. Paths relative to that repository.

| What | File |
|---|---|
| `books` pull / push and merge | `apps/readest-app/src/pages/api/sync.ts` (`GET`: `queryTables`, `fetchPagedBooks`; `POST`: `upsertRecords('books', ['book_hash'], …)`) |
| Row shape | `apps/readest-app/src/utils/transform.ts` (`transformBookToDB`, `transformBookFromDB`), `src/types/records.ts` |
| Upload, download, list, delete, stats | `apps/readest-app/src/pages/api/storage/{upload,download,list,delete,stats}.ts` |
| Quota | `apps/readest-app/src/utils/access.ts` (`getStoragePlanData`, `STORAGE_QUOTA_GRACE_BYTES` = 10 MB), `src/services/constants.ts` (`DEFAULT_STORAGE_QUOTA`: free 500 MB, plus 5 GB, pro 20 GB) |
| File keys | `apps/readest-app/src/utils/book.ts` (`getRemoteBookFilename`, `getCoverFilename`), `src/utils/bookFileKey.ts`, `src/services/constants.ts` (`CLOUD_BOOKS_SUBDIR`) |
| How clients upload and delete | `apps/readest-app/src/services/cloudService.ts` (`uploadBook`, `deleteBook`), `src/libs/storage.ts`, `src/utils/transfer.ts` (`webUpload`: plain `PUT`); `apps/readest.koplugin/library/syncbooks.lua` (`uploadBook`, `uploadAndRecord`, `deleteCloudFiles`, `build_file_key`, `build_cover_key`), `readest-sync-api.json` (`pullBooks`, `getUploadUrl`, `getDownloadUrl`, `listFiles`, `deleteFile`) |

### Listing: `GET /api/sync?since=0&type=books`

Same auth as configs. Returns `{"books": [ …raw `books` rows… ], …}`, snake_case, ISO timestamps: `book_hash`
(the partial MD5, so a Readest book and a Folito import of the same file have the same id), `meta_hash`,
`format` (`"EPUB"`, `"PDF"`…), `title`, `author`, `source_title`, `group_id`/`group_name`, `tags`, `progress`
(array here), `reading_status`, `cover_hash`, `metadata` (JSON **string**), `created_at`, `updated_at`,
`deleted_at`, **`uploaded_at`**, `synced_at`. Without `limit` the server pages internally (1000 rows a page)
and returns everything newer than `since` on the server-stamped `synced_at` cursor. A first pull of an empty
library gets one placeholder row with hash `00000000000000000000000000000000` and `deleted_at` set.

- **Uploaded** = `uploaded_at` is set: the file (and usually `cover.png`) is in Readest's storage. A row without
  it only syncs progress and has no file; the koplugin hides those (`VISIBLE_BOOK_SQL`), and so does Folito.
- **Deleted** = `deleted_at` set (a tombstone). Folito shows a Readest book only when `uploaded_at` is set,
  `deleted_at` is null, the hash is not the placeholder and the format is EPUB.

### Files: `/api/storage/*`

Every route answers 403 `{"error":"Not authenticated"}` for a bad token, like `/sync`.

- **Keys.** A book file is stored at `{user_id}/Readest/Books/{book_hash}/{name}.{ext}`; `{name}` is the hash on
  S3 deployments and for the koplugin / Calibre plugin, but the (sanitized) title for the Readest app on R2.
  The cover is always `{user_id}/Readest/Books/{book_hash}/cover.png`. `download` and `delete` resolve any
  5-segment `…/Readest/Books/{hash}/{anything}.{ext}` key they cannot find by hash and extension
  (`parseBookFileKey`), so Folito asks for `{user_id}/Readest/Books/{hash}/{hash}.epub` and gets the stored file
  whatever its name. `user_id` is the Supabase user id from the sign-in response.
- **Download.** `GET /api/storage/download?fileKey=<key>` → `{"downloadUrl": "<presigned URL, 30 min>"}`, or 404
  `{"error":"File not found"}`. The file is then fetched with a plain `GET` of that URL (no auth header).
  (`POST` with `{fileKeys: […]}` returns `{downloadUrls: {key: url}}`.)
- **Upload.** `POST /api/storage/upload` `{fileName, fileSize, bookHash}` with `fileName` relative to the user
  (`Readest/Books/{hash}/{hash}.epub`; keys with `..`, `\`, a leading `/` or empty segments get 400 `Invalid fileName`;
  `fileSize` must be a positive integer). The server inserts the `files` row first (the reservation), then checks
  the quota, and answers `{uploadUrl, fileKey, usage, quota}`; the client `PUT`s the bytes to `uploadUrl`
  (presigned, 30 min, no auth header, `Content-Length` = `fileSize`). Re-uploading an existing key is signed with
  the recorded size and adds nothing to usage.
- **Marking a book uploaded.** Storage does not touch `books`: after the PUT the client pushes the row with
  `uploadedAt = updatedAt = now` and `deletedAt = null` (`cloudService.uploadBook`; the koplugin's
  `uploadAndRecord`). Folito does the same. The cover is a separate upload of `Readest/Books/{hash}/cover.png`
  (same `/storage/upload` + PUT; the Readest app's `cloudService.uploadBook` uploads it next to the book). Folito
  uploads it after the book when the EPUB has a raster cover: the image `EPUBMetadataReader` finds, as a PNG of at
  most 1024 px. Best effort: if it fails, the book is still uploaded and the Readest apps show their placeholder.
  Books without a cover upload none.
- **List.** `GET /api/storage/list?bookHash=<hash>` → `{files: [{file_key, file_size, book_hash, …}], total, page,
  pageSize, totalPages}` (every file of the book, cover included).
- **Delete.** `DELETE /api/storage/delete?fileKey=<key>` → 200 `{message}`, 404 when missing. Deleting a book from
  Readest = delete every listed file, then push the row with `deletedAt = updatedAt = now` and `uploadedAt = null`
  (koplugin "Remove from Cloud & Device": `deleteCloudFiles` + tombstone push; the app's `deleteBook('both')`).
  The app also purges per-book replica data with `/storage/purge`; those files carry the same `book_hash`, so
  the list-then-delete loop removes them too.
- **Stats.** `GET /api/storage/stats` → `{totalFiles, totalSize, usage, quota, usagePercentage, byBookHash}` (bytes).
  Folito shows `usage` of `quota` in Settings.

### Pushing a `books` row back

`POST /api/sync {"books": [row], "notes": [], "configs": []}`, camelCase `Book` fields (`hash`, `metaHash`,
`format`, `title`, `author`, …, timestamps in epoch ms). When the client's `updatedAt` (or `deletedAt`) is newer,
the server **replaces the row** with what was sent, after grafting its own newer reading status, cover, metadata,
group and page count (field-level merges in `sync.ts`), and `transformBookToDB` turns every missing field into
null. So Folito never pushes a partial row: it sends back every field it received (`ReadestCloudBook.wireRow`)
and changes only `uploadedAt`, `updatedAt` and `deletedAt`. A book Readest has never seen gets the koplugin's
minimal row (`hash`, `metaHash`, `format: "EPUB"`, `title`, `author`, `createdAt`, `updatedAt`, `uploadedAt`).

### Reading status ("Finished")

Research date: 2026-11-15, against readest/readest `main` at `a60b7ee`.

- **Values.** `ReadingStatus = 'unread' | 'reading' | 'finished' | 'abandoned'` (`src/types/book.ts`; the app shows
  "Unread", "Finished", "On hold"), or null/absent for no status. `ReadStatus` in ReaderCore uses the same raw
  values; an unknown value reads as "no status".
- **Clock.** `reading_status_updated_at` (`readingStatusUpdatedAt`, ms on the wire) is bumped only when the status
  changes. The server merges the status on that clock, field by field, whichever side wins the row by
  `updated_at` (`resolveReadingStatusMerge` in `pages/api/sync.ts`: newer wins, ties to the client, null = 0;
  issue #4634 there). When the server keeps its row (the client's `updated_at` is not newer) it rewrites the row
  only if a resolved field **value** differs (`readingStatusChanged`): it then grafts the status and its timestamp
  and leaves `updated_at` alone (`buildStatusPropagationRow`); peers pick it up through `synced_at`. A push of the
  status the row already has, with a newer timestamp, is a no-op: the stored timestamp stays the old one. Seen
  live (PR #157): a row whose tombstone kept `finished` from an earlier run ignored a newer "finished", and a later
  "unread" with a timestamp between the two then won, correctly by the stored clock.
- **What Folito sends** (`ReadestLibraryClient.setReadingStatus`). Mark as Finished / Mark as Unread (the same two
  actions as the Readest book menu, `withReadingStatus`):
  1. fetch the book's current row (`GET /api/sync?since=0&type=books&book=<hash>`);
  2. push only when the local mark is strictly newer than the row's `reading_status_updated_at` and its status
     differs (`ReadStatusMerge.reconcile`); otherwise send nothing and keep the row's status;
  3. push that freshly fetched row with only `readingStatus` and `readingStatusUpdatedAt` changed. Unlike the
     Readest app, Folito does **not** bump `updatedAt`: the server keeps its own row and grafts only the status, so
     the row's other fields (progress, tags, groups, metadata) are never replaced, and they are the server's
     current values anyway. Readest clients see the change through `synced_at` and merge the status by its own
     clock (`pickFresherReadingStatus`), so not bumping `updatedAt` does not hide it; it only keeps the
     date-sorted library from reordering.
  The answer is the authoritative row. The server's own merge stays the second guard against a race with another
  device between the fetch and the push.
- **Merge on the iPhone** (`ReadStatusMerge.reconcile`, after every Library refresh and every status change): for a
  local book paired with a row, the newer of the two marks wins. A newer Readest status is taken locally (and sent
  to the watch); a newer local one (set on the iPhone or accepted on the watch) is pushed, only when it differs. A
  newer Readest value is never overwritten. Offline, the push waits for the next refresh. A book only in Readest is
  marked directly on its row (needs a connection).
- **The watch** has no `books` client: a book marked finished there reaches Readest through the iPhone (library
  context, docs/WATCH_CONNECTIVITY.md "Read status").

### Errors and quota

| Answer | Meaning | Folito |
|---|---|---|
| 403 `{"error":"Not authenticated"}` (or 401) | bad / expired token | refresh once, retry |
| 403 `{"error":"Insufficient storage quota","usage":n}` | upload does not fit (`usage > quota + 10 MB grace`) | `ReadestError.quotaExceeded`: "Your Readest storage is full…" |
| 403 `{"error":"Unauthorized access to the file"}` | not the user's file | reported as is |
| 413 `{"error":"File too large"}` | only for public media/temp uploads | `fileTooLarge` |
| 404 `{"error":"File not found"}` | no such file (download, delete) | download: "Readest no longer has this book's file"; delete: counts as done |
| 400 `Invalid fileName` / `Invalid fileSize` / `Missing or invalid fileKey` | bad request | `server(400)` |
| 500 `Could not create presigned post` … | server | `server(500)`, transient |
| S3/R2 XML error on the presigned PUT/GET (`<Code>…</Code>`) | expired or bad signature | `server(status, code)` |

Quota per plan (`DEFAULT_STORAGE_QUOTA`): free 500 MB, plus 5 GB, pro 20 GB, plus purchased storage. Only book
files count against it (covers in the public bucket are not metered).

### The iPhone's own session

Supabase refresh tokens rotate and are single use, and the watch owns the sync session (see "Who refreshes the
session"). The Library therefore signs in a **second time** with the same email and password when the user signs
in on the iPhone (one extra password grant), and keeps that session only in the iPhone Keychain
(`readest_library_session`, not part of the connector's `storageKeys`, never sent to the watch). The iPhone
refreshes it itself. Sign Out (or switching services) revokes both sessions (`logout?scope=local`). Users who
signed in before this feature have no library session: the Library asks them to sign out and in again.

### What the iPhone does

- **Browse.** The Library merges local books with the account's available rows by hash (`LibraryMerge`):
  local-only, local and in Readest (`checkmark.icloud`), Readest-only (cover from `cover.png`, `icloud.and.arrow.down`).
  A local book with no row of its hash is paired with an unclaimed row of the same `meta_hash`, else with the only
  unclaimed row of the same title and author (case, accents and punctuation ignored) when no other local book
  shares them. The last list and the covers are cached for offline use.
- **Search, sort and browse** (#114, README "Search, sort and browse"). A Readest-only book is found by its row's
  `title` and `author`; its series is read from the row's `metadata` (a JSON string, or an object in a cached
  row): Readest's `series` and `seriesIndex`, else foliate-js's `belongsTo.series` (`{name, position}` or a list
  of them); a position may be a number or a numeric string ("2.5"). *Recently Added* uses `created_at` (else
  `uploaded_at`), *Recently Read* the row's `updated_at` and `reading_status_updated_at`
  (`ReadestCloudBook.series` / `createdAt`, `LibraryBrowseFacts`). A local book whose EPUB has no series takes its
  row's.
- **Download** = presigned GET, then the normal import pipeline, except that the book takes the row's `book_hash`
  and `meta_hash` as its ids instead of those computed from the bytes. Readest's `book_hash` is not always the
  partial MD5 of the file `/storage/download` serves (seen with a real account, issue #103: the downloaded book was
  listed twice and opened at 0 %), and the Library row and the progress-sync row both go by that id. The book is then
  sent to the watch as usual. Readest-only books are never sent to the watch.
- **Relink.** A book downloaded before that (paired with its row only by metadata) takes the row's ids after the
  next refresh: its kept original EPUB is processed again under them and replaces the old copy, on the watch too.
- **Upload** (explicit, or the opt-in "Upload Imported Books Automatically") sends the original EPUB, which the
  iPhone keeps next to the converted book since this feature (books imported earlier must be imported again).
- **Remove Download** deletes the iPhone and watch copies only; nothing is sent to Readest.
- **Delete from Readest** = list + delete files + tombstone, after an explicit confirmation.

### Only books in the library sync (issue #167)

The watch syncs a book's position with Readest only while the book is linked to a row of the user's Readest
library (by hash, or by `meta_hash` / title and author until it is relinked). The iPhone sends the linked hashes to
the watch in its settings context (`readestLinked`, docs/WATCH_CONNECTIVITY.md); for any other book the watch makes
no `GET` or `POST /api/sync` at all and shows no sync glyph, and the reader menu says the book is not in the
Readest library. On the iPhone such a book's details show no Sync section, only a footnote under *Upload to
Readest*. *Upload to Readest* (or the opt-in automatic upload, or a download from Readest) adds the book to
the list, so it syncs from the next settings update on. While the iPhone has no listing yet (no library session,
or never refreshed) the key is absent and every book syncs, as before. Independently, "Sync Progress for This
Book" (iPhone book details, watch reader menu) keeps a book off Readest entirely: no position, and no read status
written to its row. See docs/SYNC_CONNECTORS.md, "Which books sync".

### Terms

The Terms of Service and Privacy Policy (re-read 2026-11-04) have no clause against third-party clients using
the storage API with the user's own account; uploads count against the user's own quota, and the koplugin and
Calibre plugin use exactly these endpoints. No blocker.

## Notes: bookmarks and highlights (issue #70)

Research date: 2026-12-05, against readest/readest `main` at `98fc86c`. Paths relative to that repository.

| What | File |
|---|---|
| `BookNote` (push shape: camelCase, epoch ms) | `apps/readest-app/src/types/book.ts` (`BookNote`, `BookNoteType`, `HighlightStyle`, `HighlightColor`) |
| `book_notes` row (pull shape: snake_case, ISO dates) | `apps/readest-app/src/types/records.ts` (`DBBookNote`) |
| Conversion | `apps/readest-app/src/utils/transform.ts` (`transformBookNoteToDB`, `transformBookNoteFromDB`) |
| Pull / push and merge | `apps/readest-app/src/pages/api/sync.ts` (`GET`: `queryTables('book_notes', ['id'])`, `dedupeLatest`; `POST`: `upsertRecords('book_notes', ['book_hash', 'id'], …)`, `outranksCopy`, `keepOmittedNoteColumns`) |
| How the Readest apps handle notes without a CFI | `apps/readest-app/src/app/reader/hooks/useNotesSync.ts` (`convertXPointersOnPull`) |
| A client that syncs notes with XPointers only | `apps/readest.koplugin/readest_syncannotations.lua` (`buildNoteDescriptor`, `push`, `pull`, `recordDeletion`) |

Fields Folito uses: `id`, `type` (`bookmark`, `annotation`; `excerpt`, `notebook` and `ink` are ignored),
`bookHash`/`book_hash`, `metaHash`/`meta_hash`, `cfi`, `xpointer0`, `xpointer1`, `page`, `text`, `style`, `color`,
`note`, `createdAt`/`created_at`, `updatedAt`/`updated_at`, `deletedAt`/`deleted_at`.

- **Pull**: `GET /sync?since=0&type=notes&book=<book_hash>&meta_hash=<meta_hash>`, the koplugin's full pull. The
  answer holds every note of the book (either hash), tombstones included, one row per `id` (the one changed last).
- **Push**: `POST /sync {"books": [], "notes": [...], "configs": []}`, notes as the koplugin sends them (camelCase,
  epoch ms, `deletedAt` null for a live note). Per `(book_hash, id)`: a new note is inserted with `updated_at` =
  server time; an existing one is updated only when the push is newer (`deletedAt` or `updatedAt` strictly later).
  Ids must be distinct within a push (a duplicate rejects the batch).
- **When**: on the watch, when an EPUB or KEPUB book is opened (after the progress check) and when it is closed if
  a bookmark or highlight changed meanwhile (also a deletion made on the iPhone). No queue: each run compares the
  whole state, so a failed run is simply repeated next time. Quiet: failures do not change the reader's sync glyph.
- **Which books**: the same as progress (Readest active, book in the Readest library, "Sync Progress for This
  Book" on) and only EPUB/KEPUB books, which the iPhone lists in its settings context (`epubBooks`). TXT, FB2,
  HTML, MOBI, AZW and AZW3 books have no KOReader XPointers: they sync their position by percentage and no notes.
  KOReader Sync has no notes at all.
- **Ids**: Folito's own notes are `folito-<uuid>` (a highlight split at spine items: `folito-<uuid>`,
  `folito-<uuid>-1`, …), so their Folito id is always read back from the note. A note made in Readest or KOReader
  keeps its id; the watch gives it a UUID derived from it (md5, so the same on every sync) and remembers the pair
  per book (`ReadestNoteIDStore`, `readest.noteIDs`, removed with the book). A Readest note on exactly the passage
  (or position) of an existing Folito item is paired with it instead of duplicating it.
- **Merge** (`ReadestNotesSync.reconcile`): per Folito id, the newer side wins in whole milliseconds; a note's
  change is the later of `updated_at` and `deleted_at`; on a tie a deletion wins (the server's own rule). Readest
  wins: the watch takes the deletion, or the note's passage. Folito wins: its state is pushed; a deletion is a
  tombstone of each live note, built from the server's row so its other fields (`cfi`, `color`, `note`…) are sent
  back unchanged (a push writes every column it names). A Folito item Readest does not have is pushed; a Folito
  tombstone that never reached Readest is not.
- **Placing a note**: by `xpointer0`/`xpointer1` (exact), else by its CFI (`HighlightCFI`, approximate: element
  indices are counted over the elements that hold text). A note that cannot be placed in the watch's copy is left
  out (and left alone on the server).
- **What Folito sends**: highlights as `type: "annotation"`, `style: "highlight"`, `color: "yellow"`, `note: ""`,
  the passage's `text`, `xpointer0`/`xpointer1` and **no `cfi`**. The Readest apps make the CFI themselves from the
  XPointers with the real document (`convertXPointersOnPull`), as they do for the koplugin's notes; that is more
  exact than Folito's CFI, whose element counting can be off by the elements without text (images, empty anchors).
  Bookmarks go as `type: "bookmark"` with `xpointer0` and the first words as `text`.
- **Across chapters**: a Readest note (and a CFI range) cannot leave its spine item, so a highlight that runs into
  the next file is **split** into one note per spine item (`HighlightRange.splitBySpineItem`) rather than clamped
  to the first: Readest then shows the whole passage. Back on the watch the pieces are one highlight again; a
  deletion of any piece in Readest deletes it.
- Style, color and the reader's note are kept on the server but not shown on the watch: every Readest highlight
  (underline and squiggly too) shows as a normal Folito highlight.

## Progress mapping

Readest keeps two position fields per book: `location` (an EPUB CFI, written only by the Readest apps) and
`xpointer` (a **KOReader/crengine XPointer**, written by the koplugin and by the Readest apps, which convert
their CFI with `getXPointerFromCFI`). Plus `progress = [current page, total pages]` in the writer's own
pagination.

Folito positions are already KOReader XPointers (the same strings Folito sends to KOSync), so:

- **Push**: `xpointer` = Folito's XPointer of the line at the top of the watch screen (the paragraph's
  XPointer plus `/text().N` when the line is not the paragraph's first, see below); `progress` = `[block index + 1, block count]`
  (Folito's "pages"), or `[round(percentage × 1000), 1000]` when unknown (never `[0, n]`: Readest ignores
  page 0); `updatedAt` = when the position was reached (epoch ms), not when it is sent; `location` is never
  sent.
- **Pull**: the row whose `book_hash` equals the file's partial MD5 gives the XPointer and
  `percentage = progress[0] / progress[1]`. A sibling row (same `meta_hash`, other `book_hash`) contributes
  only its fraction, and only when it is further than the exact row by more than 0.002, exactly like
  Readest's `applyRemoteProgress` (a sibling's XPointer belongs to a different file). Rows with `deleted_at`
  are ignored. The open-book offer then uses Folito's normal XPointer resolver with the percentage fallback.
  The exact row's `location` (CFI) is read too and resolved on the watch; see *Mixed rows* below.
- **Own progress**: rows carry no device id, so the watch remembers the last position it pushed per book
  (`OwnProgressLog`) and never offers a row that matches it or the current spot (XPointer, else page / page
  count). Percentages are not compared for this: Readest's `progress[0] / progress[1]` is not Folito's
  character fraction (block 1 of 100 is 0 % locally and 1 % in Readest).

The koplugin converts nothing: KOReader's `ui.rolling:getLastProgress()` *is* the XPointer, and
`applyBookConfig` trims it backwards until it resolves. The Readest apps convert XPointer ↔ CFI in
`utils/xcfi.ts`.

### Limitations

- **Line granularity, with paragraph fallbacks**: the watch saves the character offset of the line at the
  top edge inside its block (paragraph), locally and in the XPointer it pushes to Readest and KOSync:
  `/body/DocFragment[N]/body/.../p[3]/text().N`, N in Unicode code points as crengine counts them. The
  offset is estimated from the part of the block's laid-out height scrolled past the top edge (characters
  assumed spread evenly over the lines), so it is right within a line or so and survives text-size changes.
  At the start of a block no `text()` part is sent, as before. Limits: the offset counts the whole block's
  text, so in a paragraph with inline markup (`<em>`, links) it can point past crengine's first text node,
  and KOReader may then land elsewhere in that paragraph; incoming offsets are only honoured for an exact
  block path and the first text node (`text()` / `text()[1]`), else the reader opens at the block's start
  (see `docs/DISCREPANCIES.md`). Readest's `progress` stays block-based (`[block index + 1, block count]`).
- **The Readest apps move forward only on automatic pulls**: they apply the furthest of their CFI and the
  XPointer. Going back on the watch does not move an open Readest app back; KOReader behaves the same.
- **Mixed rows**: Readest keeps one row per `(user_id, book_hash)` and Folito pushes only `xpointer` and
  `progress`, so after a watch push the row holds the Readest apps' CFI (`location`) next to the watch's
  XPointer. When the watch pushes an older spot after the Readest apps wrote a further one (its `updatedAt`
  is newer), the CFI stays ahead of the XPointer. The Readest apps follow the CFI (e.g. 58 %); before this
  fix the watch saw only its own XPointer (e.g. 30 %, the last position it pushed) and offered nothing, and
  *Go to Synced Position* jumped to where it already was. The watch now parses the CFI (`EPUBCFI`, `CFIResolver`) and, when
  it resolves to a spot further than the row's XPointer by more than 0.5 % of the book, treats that spot as
  the remote position: "Continue where you left off?" on open, and *Go to Synced Position* goes there. When
  the CFI and the XPointer agree, or the CFI is behind, the XPointer is used as before; a row with only one of
  them uses that one. While the check runs and the offer is unanswered (until the reader reads past it), the
  watch pushes nothing.
- **CFI precision**: `epubcfi(/6/N!/4/...)` (range CFIs: common parent + start; `[id]` assertions and
  offsets ignored) maps `N / 2` to `DocFragment[N/2]`, then each even step `k` to the `k / 2`-th element
  child, matched level by level against the distinct elements the chapter's text blocks go through. Exact
  for runs of paragraphs; element siblings without text (images, empty anchors, `<hr>`) are not counted, so
  the watch can land a few blocks later in the same chapter. The watch lands at the block's start (the CFI's
  character offset is not used). A spine item without text lands at the next chapter.
- **Positions written only as CFI**: when the Readest app fails to convert its CFI, it pushes `xpointer: ""`;
  Folito then places the CFI (above), else uses `progress`, a page fraction of Readest's pagination, and lands
  by percentage.
- **Different files**: positions only match for the same EPUB file (same partial MD5). Re-downloads with a
  different file but the same metadata sync by fraction only.
- **Clock skew**: last-writer-wins uses device clocks. A device whose clock runs ahead can keep winning
  until real time catches up (also true for the koplugin).

## Book identity

| Readest | Folito | Notes |
|---|---|---|
| `book_hash` | `ProcessedBook.documentHash` = `DocumentIdentity.partialMD5` | Readest's `partialMD5` (md5.ts) and KOReader's `util.partialMD5` are the same algorithm, including the first sample at offset 0 (see DISCREPANCIES.md). The koplugin pushes `partial_md5_checksum` as `bookHash`. |
| `meta_hash` | `ProcessedBook.metaHash` = `DocumentIdentity.metaHash` | md5 of NFC `"title|authors|identifiers"`, preferred identifier uuid > calibre > isbn. Not replicated: PDF filename salt, empty-title fallback, `altIdentifier` (DISCREPANCIES.md). |

Both are sent; the server ORs them on pull.

## Terms and licence

- **Terms of Service** (readest.com/terms-of-service, last updated 2024-11-29): no clause on third-party
  clients, API access, automated access or rate limits. Acceptable use forbids illegal/unauthorized use and
  distributing harmful content. It states Readest is AGPL-3.0 free software.
- **Privacy Policy** (readest.com/privacy-policy, last updated 2025-06-06): sync is optional and
  user-controlled; nothing about third-party clients.
- **Licence**: the repository (including the koplugin) is AGPL-3.0. Folito copies no Readest code: it
  implements the same public HTTP protocol from scratch. The only value taken verbatim is the public anon key
  (a configuration value, not code), which every Readest client ships.
- **API stability**: no published, versioned API. The endpoints are the ones Readest's own KOReader plugin
  and Calibre plugin use, so breaking them would break Readest's clients too, but they can change without
  notice. Folito's live integration test (below) catches that.
- **Verdict**: no blocker. A user signing in to their own Readest account from another client is allowed by
  the current terms. Folito must not imply it is a Readest product (the settings say so) and should respect
  the service (debounce, backoff, no automatic sign-in loops).

## Tests

- `ReadestSyncTests` (unit, Linux): request/response shapes above, token rotation and single shared refresh,
  403 "Not authenticated" retry, dead session, mapping (exact vs sibling), LWW, error dispositions.
- `ReadestConnectorConformanceTests`: the generic connector conformance suite against `FakeReadestServer`,
  which reimplements the `sync.ts` merge rules.
- `ReadestIntegrationTests` (live): skipped unless `READEST_TEST_EMAIL` and `READEST_TEST_PASSWORD` are set.
  CI runs it in the Linux workflow (`readest-integration` job) when the repository secrets of the same names
  exist. It writes one config row for the fake book hash `f0111070000000000000000000000001`, and the library test
  uploads the English sample book (`iOSApp/Resources/SampleBooks/sample-en.epub`, ~25 KB), lists it, downloads it
  byte for byte, reads the storage stats and deletes it again (files and row, also when an assertion fails), so
  use a dedicated test account. Credentials are never printed.
- `ReadestLibraryTests` (unit, Linux): request building for every library and storage call, row parsing and the
  lossless push-back, quota/error mapping, and the merge of local and Readest books with the filter.
- `ReadestNotesTests` (unit, Linux): note ids, the split at spine items (with the CFI of each piece), placing
  notes by XPointer or CFI, the merge (newer wins, tombstones, ties, pairing with an existing item), the note row
  and push shapes, the `type=notes` requests, and which books sync notes. `ReadestNotesSyncTests` (watch unit
  tests, macOS CI): the reader's sync on open and on close, the iPhone relay, and books left alone.
