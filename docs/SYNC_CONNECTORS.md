# Progress sync connectors

Folito syncs reading positions through **connectors**: one per sync service. Today there are two,
**KOReader Sync** (`kosync`, any KOSync-compatible server) and **Readest** (`readest`, Readest Cloud; see
[READEST_SYNC.md](READEST_SYNC.md)). The design makes a new service (Calibre-Web/OPDS progress, Kavita, Komga,
Moon+ Reader, a WebDAV file...) a self-contained addition.

## Design

All of it lives in ReaderCore (`Packages/ReaderCore/Sources/ReaderCore/Sync/`), Linux-testable.

| Type | Role |
|---|---|
| `BookIdentity` | Every id Folito knows for a book: KOReader partial MD5 (= Readest `book_hash`), Readest `meta_hash`, file name, title, authors. Each connector picks what it needs. |
| `ReadingPosition` | Connector-neutral position: KOReader XPointer, percentage (0...1), chapter, page / page count (Folito: block index + 1 / block count), timestamp, device id and name, and an optional EPUB CFI read from the service (never pushed). |
| `SyncConnectorDescriptor` | Static description: stable `id`, English `displayName` and `summary` (the apps localize them), `capabilities` (progress pull / push; `annotations`: bookmarks and highlights through `AnnotationSyncing`, Readest only, see docs/READEST_SYNC.md "Notes"), `authKind` (none, username/password, email/password, token, OAuth), declarative `credentialFields` (the settings form), `storageKeys` (Keychain accounts), `staleCheckRequiresDeviceID`, `hosts`. |
| `SyncConnector` | A signed-in connection: `authorize()`, `fetchProgress(for: BookIdentity)`, `pushProgress(_:for:)`. |
| `SyncConnectorFactory` | Builds connectors: `signIn(fields:)` turns the form into the credentials to store (KOSync: validation only; Readest: a password grant returning a session), `makeConnector(credentials:store:)`, `signOut`, `formValues`, `accountLabel`, and `watchCredentials(from:)`: what the watch gets (default: the stored credentials). It must never contain a password; KOSync returns server, user and the MD5 auth key instead (`kosync_key`). The conformance test checks that no secret typed in the form reaches the watch. |
| `SyncCredentials` / `SyncCredentialStore` | A flat `[storageKey: String]` map; the store lets a connector persist rotated tokens. |
| `SyncConnectorRegistry.standard` | The list of factories, in picker order. |
| `SyncQueue` | Connector-agnostic: latest entry per book, debounce, exponential backoff, attempt cap, dedupe of unchanged positions, stale check, persistence. Every entry (`SyncEntry`) records the `connectorID` it was made for. |
| `SyncErrors` / `SyncErrorClassifying` | Maps any connector error to transient (retry), unauthorized (keep, stop) or permanent (drop). |
| `SyncSettingsWire` | The generic phone -> watch payload: `sync_connector` + `sync_credentials` (JSON of `SyncCredentials`). |

### One active connector

Only **one connector is active at a time**. Positions are queued per book with the connector id they were
recorded for; when the active connector changes, entries for any other id are dropped (`retainOnly`) and a
flush never sends an entry to a service it was not made for. Running several connectors at once is not
supported: it would need one queue per connector and a merge policy across services, for a use case nobody
has asked for (KOReader and Readest already talk to each other).

### Libraries are not part of the connector model

Connectors sync **reading positions** only. Readest also has a cloud **library** (book rows plus files); the
iPhone shows it in the Library (browse, download, upload, delete; see READEST_SYNC.md, "Library and files"),
outside the connector protocol and independent of which books the watch syncs. KOReader Sync has no library
concept: the server stores positions keyed by the file's partial MD5 for every book that is opened, and knows
nothing else about the book (no title, no file, no list). So there is no "in KOReader Sync" badge in the
Library: with KOSync every local book syncs its position, and the cloud symbols (`checkmark.icloud`,
`icloud.and.arrow.down`) only ever mean Readest.

The **read status** ("Finished", issue #113) is not part of the connector model either. Readest keeps it in the
`books` row (`reading_status`), which the iPhone reads and writes through the library client (READEST_SYNC.md,
"Reading status"). The KOSync protocol has no status field (a progress document is `document`, `progress`,
`percentage`, `device`, `device_id`, `timestamp`), and Folito does not invent one: with KOReader Sync, or with no
sync service, the status stays between the iPhone and the watch.

### Which books sync (issue #167)

Sync is set per connector, but not every book can sync with every service, and a reader may want to keep a
book off the server. `BookSyncPolicy.decide(requiresLibraryLink:linked:switchedOn:)` (ReaderCore,
`Sync/BookSyncPolicy.swift`, unit-tested in `BookSyncPolicyTests`) combines three things:

| Connector (`SyncConnectorDescriptor.requiresLibraryLink`) | Linked to a library row | "Sync Progress for This Book" | Result |
|---|---|---|---|
| any | any | off | `.switchedOff` |
| KOReader Sync (`false`: no library, any document may exist on another device) | n/a | on | `.sync` |
| Readest (`true`) | yes | on | `.sync` |
| Readest | no | on | `.notInLibrary` |
| Readest | unknown (no report from the iPhone) | on | `.sync` (the behaviour of earlier versions) |

- **Readest link.** A book syncs with Readest only when it is linked to a row of the user's Readest library: a
  fetch can never return anything for another book, and a push would only create progress for a book Readest
  does not show. Only the iPhone knows the library: it pairs each local book with its row
  (`ReadestLibraryModel.linkedHashes(in:)`: by hash, or by metadata until the book is relinked, since the
  progress lookup also matches `meta_hash`) and sends the linked hashes to the watch (`readestLinked`, see
  docs/WATCH_CONNECTIVITY.md, "Per-book sync"). The key is sent only while the iPhone knows the listing (cached or
  refreshed); without it the watch syncs every book. Uploading a book to Readest (or downloading one from it)
  adds it to the list on the next settings update, so it starts syncing by itself. The iPhone sends the settings
  context again after each import and loads the Readest rows when it becomes active without them, so "unknown"
  stays short.
- **Notes (#70).** A connector with `annotations` (Readest) also syncs a book's bookmarks and highlights
  (`BookSyncSettings.syncsAnnotations`): only when the book syncs (above) and the iPhone listed it as an EPUB or
  KEPUB (`epubBooks`); the other formats have no KOReader XPointers and sync their position by percentage only.
- **Per-book switch.** "Sync Progress for This Book" (default on) in the iPhone book details and in the watch
  reader menu, for both connectors: a `BookSyncSwitch` (`on` + stamp in ms) per book, synced iPhone <-> watch with
  last writer wins (`BookSyncSwitchMerge`, the same rule as the read status). When it is off nothing about the
  book is sent to any service: no fetch, no push, no background refresh, and the iPhone does not write the book's
  read status to Readest either.
- **On the iPhone** (`BookDetailView`): the book details show the Sync section (the switch) only while a service is
  set up and the switch can do something (`BookDetailSyncRules.showsSyncSection`, unit-tested in the iOS
  `LogicTests`). With Readest, a book known to be outside the library (`linkedHashes(in:)` is non-nil and lacks it,
  the same rule as `BookSyncSettings.isOutsideLibrary`) has no Sync section; a footnote under *Upload to Readest*
  says its progress syncs once it is in the library. An unknown link (nil) shows the section as before. The view
  reads the observable `ReadestLibraryModel`, so the section appears as soon as an upload or refresh links the book.
- **On the watch** (`SyncCoordinator`): `decisionOnOpen`, `refreshSynced` (launch, foreground, background
  refresh), `syncedPosition` and `report` make no request for a book that does not sync; the background refresh
  is not scheduled for one; the reader shows no sync glyph for it; the reader menu hides *Go to Synced
  Position*. With Readest, a book the iPhone reported outside the library gets a short note in place of the
  per-book switch (which could not make it sync); otherwise the switch has a one-line footnote saying what it does
  (on) or that the progress stays on the watch (off). When a book stops syncing (switch turned off, link reported missing, a
  switch of service) its queued positions are dropped (`SyncQueue.prune(keeping:)`).
- **Quieter glyph.** The watch shows the syncing glyph only for a request still running after about a second
  (`SlowRequestIndicator`, injectable clock), so a quick answer never flashes it. Offline and error states are
  shown as before.

### Staleness and conflicts

- Entries that waited more than `staleCheckAge` (60 s) are compared with the server first: when another
  device saved a newer position (`remote.timestamp > entry.timestamp`), the entry is dropped as superseded.
  KOSync only trusts remote positions carrying another device id (`staleCheckRequiresDeviceID`); Readest has no
  device ids but its `updated_at` is the writer's own clock, so any newer row is another write.
- Connectors should also keep the server from going backwards when the service allows it. Readest does:
  Folito pushes `updatedAt` = when the position was reached, and the server keeps the newer row.
- On opening a book the watch fetches the remote position and offers it when another device is ahead
  (`DefaultSyncConflictPolicy`, neutral `decide(local:remote:ownDeviceID:lastPushed:)`). It is never offered
  when it is the spot the reader is already at (same XPointer, or same page / page count without one) or the
  last position this device pushed for the book (`OwnProgressLog`, recorded by the watch after every accepted
  push, per connector and book). That is how the watch recognises its own write on a service without device
  ids (Readest), whose percentage (`page / pageCount`) also differs from Folito's character percentage
  (issue #105: the first block read back as "1% read on another device").
- Sync is **forward only**, like Readest and KOReader (issue #112): the open-time prompt appears only when the
  remote position is ahead of the local one by more than the policy's threshold (0.5 %). A remote position
  that is behind is ignored silently, since the local one is most likely the newer. To go back to it anyway,
  the watch reader menu (*Options*) has **Go to Synced Position** (`SyncCoordinator.syncedPosition(book:)`,
  `ReaderViewModel.goToSyncedPosition()`): it fetches the remote position and jumps there whatever its
  direction. The item is hidden while sync is off, says so when the service has no position for the book, and
  says "Already at the synced position." when the position is the one on screen (so the tap never looks dead).
- A connector may also pass an EPUB CFI in `ReadingPosition.cfi` (Readest's `location`). Only the reader holds
  the book, so the watch resolves it (`ReadingPosition.resolvingCFI(in:)`) before the open-time decision and
  for *Go to Synced Position*, and uses it when it is further than the XPointer (see READEST_SYNC.md, mixed
  rows). While the open-time check runs, and while a further position is offered and not answered (until the
  reader reads past it), the watch pushes nothing, so it cannot overwrite the newer remote position first.
- The other side is not Folito's to change: the Readest apps apply the furthest of their own and the remote
  position, and KOReader does the same by default, so a backward move made on the watch is not followed
  there ("The Readest Sync Server currently does not support backward syncing", Readest wiki).

### Apps

- **iPhone** (`iOSApp/Settings/SyncSettings.swift`, `iOSApp/Views/SyncSettingsView.swift`): the screen is
  generated from the registry: a picker (None + every descriptor), the descriptor's `credentialFields` as
  text / secure fields, "Test Connection" only when `descriptor.supportsConnectionTest`, and the account plus
  "Sign Out" for session-based connectors (`descriptor.usesSession`). Credentials go to the Keychain under
  the descriptor's `storageKeys`. Localized names and footers come from `SyncText` (one `case` per
  connector); a connector without cases falls back to its English descriptor text.
- **Watch** (`WatchApp/Services/CredentialsStore.swift`, `SyncCoordinator.swift`): receives
  `{connectorId, credentials}` over the existing settings channel (no per-connector message types), stores
  them under the same `storageKeys`, builds the connector through the registry and caches it until the next
  settings change. `ActiveSyncConnector` resolves the current connector on every queue call.
- Connector-specific UI that does not fit the generic form (an OAuth web flow, a QR code) would be a custom
  view selected by connector id in `SyncSettingsView.connectorSections`; none is needed yet.

## How to add a connector

Checklist, in order. Use the existing connectors as templates (`Sync/Connectors/KOSyncConnector.swift` for a
password service, `Sync/Readest/` for a token/session service).

### 1. Research (before code)

- [ ] Read the service's protocol from its source or official docs (endpoints, auth, request/response
      shapes, timestamps, conflict rules). Record it, with file/URL sources, in `docs/<SERVICE>_SYNC.md`.
- [ ] Check the terms of service, licence and API stability statements: are third-party clients allowed?
      Does the API need secrets a public client cannot hold? Are there rate limits? Stop if any is a blocker.
- [ ] Decide how a position maps to `ReadingPosition` (XPointer? CFI? page? percentage only?) and which
      `BookIdentity` ids identify a book. Write down the limitations.

### 2. ReaderCore

- [ ] Add `Sync/<Service>/` with the HTTP client, a `SyncConnector` and a `SyncConnectorFactory`.
      - `descriptor.id`: short, lowercase, **never changed once shipped** (it is persisted and sent to the
        watch).
      - `credentialFields`: one per form input, with `kind` (`url`, `username`, `email`, `password`,
        `token`); `defaultValue` for prefilled values.
      - `storageKeys`: prefixed with the id (`<id>_...`) so they never collide (the conformance test checks).
      - Store tokens, not passwords, when the service has sessions; if the session cannot be shared between
        devices, let the watch own it (see READEST_SYNC.md, "Who refreshes the session").
      - Errors: conform the error type to `SyncErrorClassifying` (`transient` for offline / 5xx / 429,
        `unauthorized` for rejected credentials, `permanent` otherwise).
      - `pushProgress` must never move the server backwards when the service can tell (send the position's
        own timestamp, or compare first).
- [ ] Register the factory in `SyncConnectorRegistry.standard`.
- [ ] If the connector needs an id `BookIdentity` lacks, add the field there and fill it in
      `ReaderViewModel.bookIdentity` (watch).

### 3. Tests (ReaderCore, Linux)

- [ ] A fake server for `MockURLProtocol` built from **real payloads** (copied from the service's source or
      captured traffic), next to `FakeKOSyncServer` / `FakeReadestServer` in
      `Tests/ReaderCoreTests/SyncConnectorConformance.swift`.
- [ ] A conformance test case:
      ```swift
      final class FooConnectorConformanceTests: XCTestCase {
          func testConformance() async throws {
              let server = FakeFooServer()
              try await SyncConnectorConformance.verify(ConnectorHarness(
                  factory: FooConnectorFactory(), form: ["foo_user": "alice", "foo_password": "secret"],
                  session: mockSession(server.handle)))
          }
      }
      ```
      It checks the descriptor, form validation, sign-in, push/fetch round trip, that a stale queued entry
      never overwrites a newer remote position, and that entries for other connectors are never sent.
- [ ] Unit tests for the exact request/response shapes, auth refresh (if any) and the position mapping.
- [ ] Optional live test gated on env vars (`<SERVICE>_TEST_...`), skipped when unset, wired into
      `.github/workflows/linux.yml` with repository secrets of the same names (see `readest-integration`).
      Never print credentials.

### 4. Apps and strings

- [ ] iPhone `SyncText` (`iOSApp/Views/SyncSettingsView.swift`): add cases for `serviceName`, `summary`,
      `formFooter` and `privacyFooter`; error messages in `UserFacingError.syncMessage`.
- [ ] Watch `WatchMessages.syncServiceName`.
- [ ] Every new string in `iOSApp/Resources/Localizable.xcstrings` and/or
      `WatchApp/Resources/Localizable.xcstrings`, translated into all 8 languages;
      `python3 scripts/check_strings.py` must pass. Give fields and buttons VoiceOver labels/hints.
- [ ] A custom view only if the generic form cannot express the sign-in (OAuth...).

### 5. Privacy and docs

- [ ] `docs/PRIVACY_DATA_MAP.md`: every item sent, to which host, and what is stored where.
- [ ] Privacy policy `docs/site/privacy.html` and `docs/site/es/privacy.html`.
- [ ] App Store answers `docs/appstore/APP_PRIVACY.md` (and review notes if it changes what reviewers see).
- [ ] `docs/WATCH_CONNECTIVITY.md` if the payload changes (it should not: credentials are generic).
- [ ] README features and the sync section.
