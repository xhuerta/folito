# Testing against real software

Everything below was run on Linux (Swift 6.0.3, Docker 29) from `Packages/ReaderCore`. Unit tests (`swift test`) need
nothing external; the checks in this document are gated by environment variables and skip when not configured.

## 0. What runs where

Counts are the "Executed N tests" lines of the CI run for PR #20 (unit tests) and the test methods of the UI
test targets.

| Suite | Where | Command / job | Executed |
|---|---|---|---|
| ReaderCore unit tests | Linux (`linux.yml`); on macOS only compiled, as part of both apps | `swift test` in `Packages/ReaderCore` | 190 (14 skipped: env-gated) |
| KOSync integration | Linux, service container | job `kosync-integration` (`KOSYNC_TEST_URL`) | see section 1 |
| Readest Cloud integration (live) | Linux | job `readest-integration`, only with secrets `READEST_TEST_EMAIL` / `READEST_TEST_PASSWORD` | skipped otherwise; see docs/READEST_SYNC.md |
| Sync connector conformance | Linux + macOS | `SyncConnectorConformance.verify` per connector (`*ConnectorConformanceTests`) | see docs/SYNC_CONNECTORS.md |
| iOS app tests (`FolitoTests`: LogicTests, PresentationTests, TypographySyncTests, SecondaryTextContrastTests, HighlightsTests, …) | macOS runner, iPhone simulator | `xcodebuild test -scheme Folito -skip-testing:FolitoUITests` | 35 (1 skipped) |
| watchOS app tests (`FolitoWatchTests`: LogicTests, ReaderChromeTests, TypographyDictionaryTests, AccessibilityTests, HighlightReaderTests, ReadestNotesSyncTests, ComplicationTests, AppIntentsTests) | macOS runner, Apple Watch simulator | `xcodebuild test -scheme FolitoWatch -skip-testing:FolitoWatchUITests` | 74 + 13 complication tests |
| Complication screenshots (`FolitoWatchTests/ComplicationSnapshotTests`: every family as default, tinted, redacted, Always On and placeholder, plus Smart Stack and a contact sheet, rendered with `ImageRenderer`) | macOS runner, Apple Watch simulator, every PR (`watch` job, same test run) | PNG attachments exported as the `complication-screenshots` artifact (UI tier only: `main` and PRs labelled `ui`) | 1 |
| Welcome tour UI tests (`FolitoUITests/OnboardingUITests`: walk-through, sample book, Skip, Settings) | macOS runner, iPhone simulator; UI tier (`ios` / `ios-ui-2` jobs on `main` and on PRs labelled `ui`, see "UI shards") | `xcodebuild test -scheme Folito -only-testing:FolitoUITests/OnboardingUITests`; page screenshots in the `onboarding-screenshots` artifact | 5 |
| Online book details UI tests (`FolitoUITests/OnlineMetadataUITests`: Settings › Book Details, Find Details Online, confirmation sheet, Remove Online Details; mocked Open Library, no network) | macOS runner, iPhone simulator; UI tier (`ios` / `ios-ui-2` jobs on `main` and on PRs labelled `ui`, see "UI shards") | `xcodebuild test -scheme Folito -only-testing:FolitoUITests/OnlineMetadataUITests`; screenshots in the `online-metadata-screenshots` artifact | 6 |
| Catalogs UI tests (`FolitoUITests/CatalogsUITests`: Catalogs list, a section, a page of books, a book, Add Catalog and its error; a page that needs a sign-in, Sign In with a wrong and the right password, Edit Catalog and Remove Sign-In; search: the search field, results with Load More, a book from the results, a search that finds nothing; each at the default and the largest text size; fixed feeds, in-memory Keychain, no network) | macOS runner, iPhone simulator; UI tier (`ios` / `ios-ui-2` jobs on `main` and on PRs labelled `ui`, see "UI shards") | `xcodebuild test -scheme Folito -only-testing:FolitoUITests/CatalogsUITests`; screenshots in the `catalogs-screenshots` artifact | 6 |
| Library search and browse UI tests (`FolitoUITests/LibraryBrowseUITests`, `-UITestingSeedLargeLibrary`: eight books; search ignoring case and accents, a book opened from the results and back with the navigation bar, the field, the search and the results still there (also at the largest text size), a search that finds nothing, the sort orders, *By Series* in series order, *By Author* with a search; collections: one created from the empty *By Collection*, a book added from its details, browsed, opened and back, the collection deleted with the book kept, and two books added at once to a seeded collection, `-UITestingSeedCollections`) | macOS runner, iPhone simulator; UI tier (`ios` / `ios-ui-2` jobs on `main` and on PRs labelled `ui`, see "UI shards") | `xcodebuild test -scheme Folito -only-testing:FolitoUITests/LibraryBrowseUITests`; screenshots in the `library-browse-screenshots` artifact | 8 |
| Google Drive UI tests (`FolitoUITests/GoogleDriveUITests`, #163: an unconfigured build has no Google Drive in the + menu; with `-UITestingGoogleDrive` (placeholder OAuth client, signed in, one picked file in each state, every request fails as if offline, the browser window never opens) the entry point, the rows, *Update*, *Check for Updates*, *Sign Out of Google Drive* with its confirmation (the book stays) and a closed browser window that is not an error; at the default and the largest text size. No real Google sign-in runs in CI) | macOS runner, iPhone simulator; UI tier (`ios` job, shard ui-1, on `main` and on PRs labelled `ui`) | `xcodebuild test -scheme Folito -only-testing:FolitoUITests/GoogleDriveUITests`; screenshots in the `google-drive-screenshots` artifact | 3 |
| App Store screenshots (`FolitoUITests/AppStoreScreenshotTests`, `FolitoWatchUITests/WatchAppStoreScreenshotTests`: iPhone Library, book details and Reading tab; watch reader, word lookup, Library, sepia reader and reader menu; English here, all eight languages in `app-store-localized.yml`, run by hand) | macOS runner; `main`, manual runs and PRs labelled **`screenshots`** (not the `ui` label). One simulator per App Store display size (two iPhone sizes, one watch size), picked by `scripts/ci/appstore_simulator.py`, status bar overridden | `scripts/ci/appstore_screenshots.sh`; sizes checked by `scripts/ci/check_screenshot_sizes.py`; artifact `app-store-screenshots` (see docs/appstore/SCREENSHOTS.md) | 1 + 2 |
| Open Library live smoke test (`OpenLibraryLiveTests`: one Books API request by ISBN; skipped on network errors) | Linux (`swift:6.0` container), `openlibrary-smoke` job | `OPENLIBRARY_LIVE_TEST=1 swift test --filter OpenLibraryLiveTests` | 1 |
| Sample books (`build_samples.py --check`; parsing in ReaderCore `SampleBooksTests`) | Linux | job `samples`; `test-core` | see docs/SAMPLE_BOOKS.md |
| iOS accessibility audit (`FolitoUITests`) | macOS runner, iPhone simulator; **not on every PR** (see below) | `accessibility.yml`, `xcodebuild test -scheme Folito -only-testing:FolitoUITests/AccessibilityAuditTests`, in seven parallel shards (on PRs only those the changed files need) | 37 |
| watchOS accessibility UI tests (`FolitoWatchUITests`: audit + label / trait / AX5 checks, reader top bar, bookmarks, highlights (`WatchHighlightsUITests`: select, save, list, jump and delete, #165; `-UITestingSeedHighlights` seeds one for the audits), the Library row after Mark as Finished / Unread (`WatchLibraryRowUITests`), pictures in the text and the picture viewer (`WatchImageViewerUITests`, `-UITestingSeedIllustratedBook`, #71), chapter jumps, reading forward and up (also with fast flings) across chapter ends and text size changes on a novel-shaped seed (`WatchRealBookUITests`, `-UITestingSeedVariedBook`: 36 chapters of 8 to 70 paragraphs; the reader's position and, in Debug builds, its restore trace are exposed by `-UITestingReaderPosition` / `-UITestingRestoreTrace`; the chapter window is unit-tested in `ChapterWindowTests`)) | macOS runner, Apple Watch simulator; **not on every PR** (see below) | `accessibility.yml`, `xcodebuild test -scheme FolitoWatch -only-testing:FolitoWatchUITests` | 18 |

Readest bookmarks and highlights (#70): `ReadestNotesTests` (ReaderCore, Linux: note ids, the split at spine
items with each piece's CFI, the merge with tombstones, the `type=notes` requests against a mocked transport),
`ReadestNotesSyncTests` (watch, macOS: sync on open and on close with a fake Readest connector) and
`testSettingsContextListsTheEPUBBooks` (iPhone `LogicTests`). No live run against Readest Cloud: the
`readest-integration` job covers progress and the library only.

### CI: which workflow runs when

CI runs in tiers, so that an ordinary PR gets its feedback from the fast tier only:

| Tier | What runs | When |
|---|---|---|
| Fast | `linux.yml`; `macos.yml` build + unit tests for iOS and watch | every push of a non-draft PR, every push to `main` |
| UI | The screenshot UI suites, in the same `macos.yml` jobs after the unit tests: iPhone welcome tour, Readest library, covers, online metadata, catalogs, Library search and browse, and Google Drive in two shards (`ios` runs ui-1 after its unit tests, the parallel leg `ios-ui-2` builds and runs ui-2); watch covers screenshots (one simulator size on PRs, smallest and largest on `main`); complication screenshots export | every push to `main`; PRs with the label **`ui`** (when the label is added and on every later push); manual runs |
| App Store screenshots | One watch size in the `watch` job; two iPhone sizes in the parallel job `app-store-iphone`, one runner per size; the job `app-store-screenshots` that checks and merges them | every push to `main`; PRs with the label **`screenshots`** (when the label is added and on every later push); manual runs. Not on other PRs, `ui` included |
| Accessibility audit | `accessibility.yml`: iPhone audit in seven parallel shards, watch accessibility UI tests; on PRs only the shards and the watch audit the changed files need (below) | nightly on `main`; PRs with the label **`accessibility`**; manual runs |

Labels: add `ui` to a PR that changes views or layout, `accessibility` to one that may affect VoiceOver,
contrast or text sizes, and `screenshots` to one that changes what the App Store screenshots show (or their
tooling). A label starts its tier at once; no new push is needed.

UI shards (`scripts/ci/ui_test_shards.py`): the iPhone UI suites run as two shards by test class, ui-1
(OnboardingUITests, ReadestLibraryUITests, CoversUITests, OnlineMetadataUITests) in the `ios` job after the unit
tests, on the app it built, and ui-2 (CatalogsUITests, LibraryBrowseUITests) in the leg `ios-ui-2` of the same job, which builds the app
and runs only that shard, in parallel. Each shard uploads the screenshot artifacts of its own classes (same
artifact names as before). Every `XCTestCase` class under `iOSApp/UITests` must be in one shard or in the script's
`RUN_ELSEWHERE` (the audits, the App Store screenshots): `ui_test_shards.py --check` fails otherwise, in the
`ci-scripts` job of `linux.yml` and in the `scope` job of `macos.yml`. A new UI test class goes into one of the
shards (rebalance by the class durations in the `ios` job log).

Audit shards on PRs (`scripts/ci/pick_audit_shards.py`, job `scope` of `accessibility.yml`): the watch audit runs
when the watch app can be affected (as `pick_platforms.py` decides, except that `iOSApp/Tests/` and
`WatchApp/Tests/`, the unit tests, audit nothing). The iPhone shards run by changed file: a few screen files map to
the shards that audit their screens (e.g. `CatalogsView.swift`, `CatalogFormViews.swift`, `CatalogStore.swift` ->
`catalogs` + `signin`; `SettingsView.swift` -> `book` + `rest`; `TypographySettingsView.swift`, `SyncSettingsView.swift`,
`OnboardingView.swift` -> `rest`; `LibraryBrowseFacts.swift` -> `library` + `book` + `browse`; `GoogleDriveView.swift`,
`GoogleDriveStore.swift` -> `drive`), and every other path
that concerns the iPhone app runs all seven: `LibraryView`
(every audit starts there), the models, `Support/`, the String Catalogs, the UI test target (the audits and
their helpers), `Packages/`, `Shared/`, `project.yml`, `scripts/ci/`, the workflow. Shards a PR does not need are
not in the matrix; nightly and manual runs audit everything. When a new screen file is only audited by some
shards, add it to `SHARDS_FOR_PATH`; leaving it out only costs extra shards.

Path filtering on PRs (`scripts/ci/pick_platforms.py`, job `scope` of `macos.yml` and `accessibility.yml`, on
Linux): a PR that only touches `iOSApp/` skips the watch jobs (`watch`, the watch audit), and one that only touches
`WatchApp/` or `WatchWidgets/` skips the iOS jobs (`ios`, the App Store iPhone screenshots, the iOS audit shards).
The iOS scheme embeds the watch app, but the `watch` job builds the same targets; for such a PR the `watch` job
also runs the String Catalog comparison for the watch targets. Docs, `*.md`, Linux-only tooling and the other
workflows run neither. Anything else (`Packages/`, `Shared`, `WidgetShared`, `project.yml`, `Config`,
`scripts/ci/`, the workflow itself, unknown paths) runs both, and so does every push to `main`, the nightly audit
and every manual run. In `macos.yml` a platform that is not needed is reported by the Linux job `skipped` under
the same check name (`ios` / `watch`), so those checks exist, and pass, on every PR.

Superseded runs: every PR workflow (`linux.yml`, `macos.yml`, `accessibility.yml`, `release-check.yml`) has one
concurrency group per PR with `cancel-in-progress`, so a new push (or the `ui` / `accessibility` label) cancels
the run still going for that PR. A label that does not concern a workflow (e.g. `accessibility` for `macos.yml`)
gets a group of its own and cancels nothing. Pushes to `main`, nightly and manual runs each get a group of their
own and are never cancelled; `release.yml` and `cla.yml` are unchanged. In `macos.yml` the `ui` and
`screenshots` labels share the PR's group: the run they start reads the PR's labels again and does all the
cancelled run did.

Build once: `accessibility.yml` builds the iPhone app once (`build-ios`, `build-for-testing`), uploads
`DerivedData/Build/Products` (with the `.xctestrun`) as the short-lived artifact `ios-test-products`, and the
seven shards `ios (library|book|catalogs|signin|browse|drive|rest)` run `test-without-building -xctestrun` on the Xcode version that built it.

### Targeted runs

To rerun one test (or a few) without the whole tier, start `macos.yml` (unit and screenshot UI suites) or
`accessibility.yml` (audits) by hand with `only_testing` set. Only one job runs, `targeted (<platform>)`, which
builds the scheme and runs just those tests; its result bundle is the artifact `targeted-xcresult`. The inputs
are plain strings:

| Input | Value |
|---|---|
| `platform` | `ios` (scheme Folito, default) or `watch` (scheme FolitoWatch) |
| `only_testing` | one or more `xcodebuild -only-testing` values, comma-separated: `FolitoUITests/AccessibilityAuditTests/testBookDetailAudit`, `FolitoWatchUITests/WatchCoversScreenshotTests`, `FolitoTests/LogicTests` |
| `ref` | branch, tag or SHA to check out; empty means the branch the run was started on |

```sh
gh workflow run accessibility.yml --ref my-branch \
  -f platform=ios -f only_testing=FolitoUITests/AccessibilityAuditTests/testBookDetailAudit
# or the REST API
gh api repos/xhuerta/folito/actions/workflows/accessibility.yml/dispatches \
  -f ref=my-branch -f 'inputs[platform]=ios' \
  -f 'inputs[only_testing]=FolitoUITests/AccessibilityAuditTests/testBookDetailAudit'
```

Start the run on the branch itself (`--ref`), or give `ref` a branch that contains `scripts/ci/run_only_testing.sh`
and `.github/actions/prepare-xcode`. With `only_testing` empty, a manual run is the full workflow as before.

| Workflow | Runs on | Triggers | Typical time |
|---|---|---|---|
| `linux.yml`: `test-core` (ReaderCore `swift test`), `kosync-integration`, `strings`, `site`, `samples`, `ci-scripts` | `ubuntu-latest` | every push to `main` and every PR | 1-2 min |
| `macos.yml`: jobs `ios` and `watch` in parallel (build + unit tests on simulators, String Catalog comparison in `ios`; plus the UI tier above) | `macos-15` (arm64) | push to `main` and PRs, **except** docs-only changes (`docs/**`, `*.md`, scripts and workflows that do not affect the build); **draft PRs skip it** and it runs when the PR is marked ready for review; manual (`workflow_dispatch`, optional runner label) | fast tier: `ios` about 9 min, `watch` about 5 min, in parallel (measured on PR #87); the UI tier adds the suites' own time to the same jobs |
| `release-check.yml`: Release archive of both apps + `validate_release.py` | `macos-15` (arm64) | every push to `main`; PRs (not drafts) only when they touch `project.yml`, `Config/**`, asset catalogs, Info/plist/entitlements/privacy manifests, `InfoPlist.xcstrings`, the package manifest/pins, `scripts/validate_release.py` or the workflow; manual | 2-3 min |
| `accessibility.yml`: accessibility audit UI tests | `macos-15` (arm64) | nightly on `main` (03:17 UTC), manual, PRs labelled `accessibility` | `build-ios` (about 6 min), then per shard 7-9 min of audits; `watch` about 9 min |
| `rerun-unacquired.yml`: re-runs the jobs of a failed `Accessibility audit` run that never got a runner ("not acquired by Runner"), at most twice per run, and only when no other job failed (`scripts/ci/rerun_unacquired.py`) | `ubuntu-latest` | `workflow_run` of `Accessibility audit` (from `main`) | seconds |
| `release.yml`: signed build + TestFlight upload | `macos-15` (arm64) | tag `v*`, manual; dry run on PRs touching the pipeline | |

`main` has no branch protection or required checks. `macos.yml` no longer uses `paths-ignore` on pull requests
(only on pushes to `main`): its `ios` / `watch` checks report on every PR, from the macOS job or from `skipped`,
so they can be made required. `release-check.yml` still filters with `paths`; it is not a candidate for a
required check.

How `macos.yml` stays fast:

- ReaderCore's `swift test` runs only on Linux. The package has no Apple-only code paths (only `canImport`
  shims for `FoundationNetworking`/`FoundationXML` on Linux) and is compiled on macOS as part of both apps.
- iOS and watch are separate parallel jobs. Each runs `xcodebuild build-for-testing` for a generic simulator
  destination and the runner's architecture only, while `scripts/ci/boot_simulator.sh` picks (or creates) and boots
  the simulator in the background; then `test-without-building` on that simulator. The `ios` job also builds the
  embedded watch app, as the scheme requires.
- Only the SwiftPM checkouts (`SourcePackages`) are cached, keyed on `Package.resolved`. A DerivedData cache was
  tried and measured: repository sources get fresh mtimes on every checkout and are always recompiled, so it only
  spared the small third-party package compiles, and restoring/saving ~160 MB cost about as much. Every build is
  therefore clean: no stale build products can hide an error.
- No index store, `DEBUG_INFORMATION_FORMAT=dwarf`, `-skipPackagePluginValidation -skipMacroValidation`, unsigned;
  XcodeGen comes from its release zip instead of Homebrew.
- Runner: arm64 `macos-15` compiles 3-4x faster than `macos-15-intel` (measured on PR #25: iOS build-for-testing
  3.6-6.4 min on arm64 vs 15.5 min on Intel; the iOS job took 4.8-9.3 min on arm64 vs 20.4 min on Intel). Queue time is dominated by the account-wide limit on concurrent macOS
  jobs, which shorter jobs also relieve. If the arm64 pool is ever capacity-starved again (jobs "not acquired by
  Runner"), set the repository variable `MACOS_RUNNER` to `macos-15-intel`; every macOS workflow honours it.

Unit tests run with per-test time limits (`-test-timeouts-enabled YES`, 180 s default / 300 s maximum) and skip
`FolitoUITests` / `FolitoWatchUITests`. The accessibility UI tests are slow, so they run in
`accessibility.yml` (three iOS shards and the watch job in parallel) nightly on `main`, manually (Actions › *Accessibility audit* › *Run workflow*) and on PRs labelled `accessibility`; it is not a
required check. Details in [ACCESSIBILITY.md](ACCESSIBILITY.md#automated-audit).

Each macOS job uploads `ios-tests.xcresult` / `watch-tests.xcresult` (plus its `build.log`) as artifacts and prints a
per-case summary. The watch UI tests are described in `docs/ACCESSIBILITY.md` (Apple Watch, *Automated checks*).
Notes on the watch bundle: the watch app's `PRODUCT_NAME` is `Folito`, so `TEST_HOST`/`BUNDLE_LOADER` are set
explicitly in `project.yml`; the app also sets `WKRunsIndependentlyOfCompanionApp` so it can be installed on a watch
simulator without a paired iPhone (otherwise the test host fails to launch: "Unknown application display identifier").
Locally on a Mac: `xcodegen generate && xcodebuild test -project Folito.xcodeproj -scheme FolitoWatch -destination 'platform=watchOS Simulator,name=Apple Watch Series 10 (46mm)' CODE_SIGNING_ALLOWED=NO`.

## 1. Real KOSync server (koreader-sync-server)

- Server: the original `koreader/kosync` image (OpenResty + Redis), see `scripts/kosync-server/` (compose file + README).
  Port **17200 is plain HTTP**, 7200 is HTTPS with a self-signed certificate.
- Run: `docker compose -f scripts/kosync-server/docker-compose.yml up -d --wait`, then
  `cd Packages/ReaderCore && KOSYNC_TEST_URL=http://localhost:17200 swift test --filter KOSync`.
- CI: job `kosync-integration` in `.github/workflows/linux.yml` runs the same against a service container.
- Readest Cloud (live, dedicated test account): `cd Packages/ReaderCore && READEST_TEST_EMAIL=… READEST_TEST_PASSWORD=… swift test --filter ReadestIntegrationTests`.
- Tests: `KOSyncClientTests.testIntegration` (existing) and `KOSyncIntegrationTests` (new, 10 tests): createUser,
  duplicate user (402 -> `.userExists`), authorize, wrong password -> `.unauthorized` on auth/push/fetch, unknown
  document -> `nil`, push/fetch round trip incl. slashes in xpointer, server-assigned timestamp (seconds, client value
  ignored), unicode device name / device_id, last-write-wins overwrite (even with a lower percentage), two device ids +
  `DefaultSyncConflictPolicy` from both viewpoints, per-user isolation, invalid document id / username (403), `SyncQueue`
  against the real server (valid sent, invalid dropped), wrong base path -> error.
- Result: all pass; no client bug found. Behaviours learned from the real server (not documented elsewhere):
  - `Accept: application/vnd.koreader.v1+json` is mandatory (412 otherwise) - the client sends it.
  - Document ids and usernames containing `:` or empty are rejected with 403 on PUT/create; GET of such an id is a
    plain nginx 404 (HTML) -> client returns `nil`.
  - Percentages outside 0...1 and unknown extra fields are accepted unchanged.

## 2. Real EPUBs (Project Gutenberg)

`scripts/check_real_books.sh [SCRATCH_DIR]` downloads 8 public-domain books to a scratch dir (never committed), runs
`RealWorldBooksTests` (env `FOLITO_EPUB_DIR`, optional `FOLITO_REPORT_DIR`, `FOLITO_SKIP_INVARIANTS`) and
cross-checks hashes. Invariants per book: parse OK, JSON round trip, spine order, `globalOffset` contiguous and sum ==
`totalCharacters`, no blank blocks / U+FFFD / control chars, spans inside text, unique xpointers, **every block xpointer
resolves back to its own (chapter, block) with 0 trimmed steps**, `locate()` -> `resolve()` round trip at mid-block
offsets, percentage monotonic and <= 1. (In a debug build the invariant pass takes ~4 min for all books; the resolver
re-parses the chapter's block xpointers on every call, ~1.3 ms/call in release - fine for one resolve per book open.)

| Book (Gutenberg id) | EPUB | chapters | blocks | chars | JSON raw | zlib-6 | lzma | parse debug / release |
|---|---|---|---|---|---|---|---|---|
| Alice, EN (11) | 183 KB | 13 | 875 | 162 k | 288 KB | 75 KB | 63 KB | 0.10 s |
| Faust, DE (2229) | 186 KB | 29 | 1170 | 204 k | 358 KB | 104 KB | 89 KB | 0.15 s |
| Rashomon, JA (1982) | 82 KB | 1 | 69 | 25 k | 45 KB | 15 KB | 13 KB | 0.02 s |
| Crime and Punishment (2554) | 765 KB | 43 | 4074 | 1.15 M | 1.68 MB | 494 KB | 380 KB | 0.55 s |
| Moby Dick (2701) | 817 KB | 27 | 2888 | 1.23 M | 1.60 MB | 545 KB | 432 KB | 0.64 s |
| Pride & Prejudice, illustrated (1342) | **24.3 MB** | 17 | 2461 | 731 k | 1.06 MB | 310 KB | 241 KB | 0.42 s / 0.19 s |
| Don Quijote, ES (2000) | 933 KB | 35 | 5394 | 2.12 M | 2.82 MB | 878 KB | 659 KB | 0.97 s / 0.47 s |
| Les Miserables (135) | 9.9 MB | 379 | 13995 | 3.21 M | 5.07 MB | 1.50 MB | 1.09 MB | 1.84 s / 0.76 s |

- JSON is ~1.3-1.6 bytes per text character (xpointer + offset per block); zlib shrinks it to ~30 %. For a 1-2 MB-text
  book expect 1.5-3 MB raw / 0.5-0.9 MB compressed on the watch transfer. Apple's LZFSE typically lands between zlib and
  lzma sizes; it could not be measured on Linux.
- Memory: peak RSS of the whole test process stayed ~125 MB (baseline of the XCTest driver) while parsing the 3.2 M-char
  Les Miserables (release), i.e. parser overhead is well below that.
- Unicode (DE umlauts, ES accents/dashes, JA, entities) comes through intact; titles come from nav/NCX.
- Findings: (a) **bug fixed** - Pride & Prejudice produced a block containing only `&nbsp;` (spacer table cell); blocks
  with only invisible characters (NBSP, ZWSP, soft hyphen, BOM...) are now dropped. (b) Not a bug but a limitation:
  Gutenberg splits books into a few large XHTML files with many TOC entries each; the chapter title is the first TOC
  label pointing into the file (for the illustrated Pride & Prejudice that can be an illustration caption), and the
  watch has no sub-chapter navigation. (c) Pride: `/body/DocFragment[2]/body/table/tbody/tr/td/...` paths contain
  `tbody` as in the source markup; whether crengine would insert/omit it could not be verified without KOReader.

## 3. Document hash (partialMD5)

- Swift == `scripts/partial_md5_reference.py` for all 8 real EPUBs and all fixtures.
- New `scripts/partial_md5_luajit.lua` runs KOReader's own offset loop (`bit.lshift(1024, 2*i)`, i = -1...10) on a real
  **LuaJIT 2.1** (md5 via `md5sum`): identical to Python and Swift for the 8 EPUBs, the 6 fixtures and all 10 synthetic
  vectors in `IdentityTests` (sizes 0...20 MB). This confirms the quirk that the first sample is at offset 0
  (`lshift(1024,-2) == 0` in LuaJIT).
- Real-world xpointers from public bug reports (komga#2482, grimmory#2881, CrossInk#853) are in
  `RealWorldSamplesTests`: index-less `/body/DocFragment/body/...` (single-spine books), `text()[1].N`, `section[1]/p[4]/b[1]/...`,
  and a client that dropped `<section>` (must fall back, not crash).

## 4. Robustness / fuzzing (`RobustnessTests`, `XPointerFuzzTests`, always run)

Run on a 512 KB thread stack with a 20-60 s deadline per case; the parser must return a typed `EPUBError` or succeed.
Covered: empty/tiny/garbage files, missing file, directory, truncation at ~70 lengths, deterministic byte-flip fuzzing of
6 fixtures (150 mutants), missing container/OPF, hostile `rootfile` paths, non-package root, empty/dangling spine,
non-XHTML or missing spine items, lying zip headers, zip bomb (100 MB of `a` in 100 KB; `FOLITO_HEAVY=1`), many
medium entries (total budget), 20 k entries, 3000 spine items, billion laughs, XXE, odd numeric/named entities,
nesting depth 200...300 000 (XHTML) and 100 000 (OPF), 20 000 attributes, 2 MB single paragraph, tag soup with 20 k PIs,
UTF-16 LE/BE, UTF-8 BOM, Latin-1, invalid UTF-8, zip-slip names; plus 3000 random/hostile XPointer strings
and out-of-range `locate()` positions.

Bugs found and fixed (all with regression tests):
1. `process(epubAt:)` on a **directory hangs forever** (ZIPFoundation) -> now `invalidArchive`.
2. **No total decompression budget**: many 60 MB entries each passed the per-entry cap -> new `EPUBError.archiveTooLarge`
   (256 MB cumulative per parse). Per-chapter oversize is still skipped silently; budget exhaustion is fatal.
3. **Stack overflow (SIGSEGV)** on deeply nested OPF/NCX (100 k elements; recursive `XMLNode` walks/deinit) -> tree depth capped (128).
4. **O(depth^2) hang** (> 60 s) on 50 k-deep XHTML (path arrays copied per level) -> depth beyond 256 is flattened into its ancestor (0.3 s at 50 k, 1.8 s at 300 k).
5. **O(n^2) tag-soup lenient reader**: every `<?`/`<!` scanned to the end of the document looking for `<!--` -> 20 k such tags
   took > 60 s, now 1.3 s (debug).
6. NBSP-only blocks (see section 2).

## 5. Other book formats (`BookFormatTests`, always run, #162)

Fixtures in `Packages/ReaderCore/Tests/Fixtures/Formats`, written by `scripts/make_fixtures.py` (`build_formats`; all
texts are made for the tests). Covered:

- **Detection by content** (`FormatDetector`): every fixture, and the extension only as a hint (an EPUB named `.txt`,
  a PDF named `.epub`, a text named `.pdf`, Kobo markup in a file named `.epub`, a `.epub` that is no ZIP).
- **Refused files**, each with its own `BookImportError`: PDF, MOBI, AZW3, DjVu, CBZ, CBR; FB2 and HTML (recognized,
  no importer yet); DRM (encrypted content, Adobe `rights.xml`; font obfuscation alone is not DRM); empty, blank,
  binary (also named `.txt`), truncated TXTZ, missing file, directory; truncated and byte-flipped copies of the
  KEPUB, TXTZ, TXT and PDF fixtures import or throw, never crash.
- **KEPUB**: the same book as `book.epub` with kepubify-style markup (`koboSpan` per sentence, a word split across two
  spans, `book-columns` / `book-inner` divs) gives the same chapters, blocks, styles, XPointers and TOC; word lookup sees
  the whole word.
- **TXT**: hard-wrapped Gutenberg-style text (header title and author, a contents list that stays text, "CHAPTER I." with
  a title line in capitals), paragraphs with and without blank lines (indented starts, hyphenated line ends, CR LF, CR,
  form feed), encodings (UTF-8 with and without BOM, UTF-16 LE / BE with BOM, UTF-16 LE without BOM, Windows-1252,
  Latin-1), headings in English, Spanish, French, German, Italian, Chinese and Japanese, roman numerals, lines in
  capitals, no headings (one chapter; chapters by size for a long text), a 2 MB single line (cut at sentence ends) and
  a 10 000-character line without spaces. Every block's XPointer resolves back to it.
- **TXTZ**: Calibre layout (title, author, language, series, description and cover from `metadata.opf`), and one
  without metadata (title from the file name).
- **OPDS**: format preference EPUB > KEPUB > TXT among supported formats, FB2 taken only once supported, DRM and
  purchase links skipped; a TXT download accepted, an HTML page in its place refused (`OPDSTests`).

### HTML and HTMLZ (`HTMLImportTests`, always run, #162)

Fixtures in `Packages/ReaderCore/Tests/Fixtures/HTML`, written by `scripts/make_fixtures.py` (`build_html`; all texts
are made for the tests). Covered:

- **Sloppy HTML**: no `<html>`/`<body>`, upper-case tags, unclosed `<p>`, `<br>`, `&nbsp;` / `&mdash;` / `&amp;`;
  `<title>`, `<style>`, `<script>` (with markup inside, and closed in another letter case) and `<nav>` left out; an
  unclosed `<head>`; well-formed XHTML; title from `<title>` (else the first `<h1>`, else the file name), author from
  `<meta name="author">`, language from `<html lang>`.
- **Encodings**: Windows-1252 declared in an `http-equiv` meta, `<meta charset>` UTF-8 and Latin-1, a stale Latin-1
  declaration on a UTF-8 file, a BOM over a declaration, no declaration, the XML declaration.
- **Chapters and TOC**: h1/h2 (depths 0 and 1), h3 only when there are neither, headings with no text between them in
  one chapter, no headings (one chapter, no TOC). Every block's XPointer resolves back to it.
- **Notes and pictures**: a `href="#fn1"` footnote becomes a note; an external picture and a missing one leave their
  alt text; HTMLZ pictures come from the zip.
- **HTMLZ**: Calibre layout (title, author, language and cover from `metadata.opf`, a picture in the text), one without
  metadata (title from the page), a truncated one, one without a page.
- **Bad input**: empty and script-only pages (`noText`), tag soup, 5 000 nested `div`s, byte-flipped copies, a page over
  `HTMLImporter.maxHTMLBytes` (`fileTooLarge`), one 240 KB paragraph (cut at sentence ends into blocks of at most
  3 000 characters, emphasis kept), 600 lines joined by `<br>` (cut at line breaks), a 10 000-character word.
- **OPDS**: an HTML download must look like markup (`OPDSClient.looksLike`).

### FB2 / FBZ (`FB2ImportTests`, always run)

Fixtures in `Packages/ReaderCore/Tests/Fixtures/FB2`, written by `scripts/make_fb2_fixtures.py` (all texts made for the
tests). Covered: description (title, authors with first / middle / last name and nickname, translator, series, language,
annotation, publisher, year, ISBN), the coverpage binary as the cover (not repeated in the text), nested sections as
chapters and a nested TOC, `<emphasis>` / `<strong>` spans, epigraph, cite, subtitle, `<empty-line/>`, a poem (one block
per stanza), a picture in the text (type sniffed from the bytes, a 200x4 rule left out as decoration), notes (`type="note"`
links into `<body name="notes">` become footnotes; that body leaves the flow; an unreferenced notes body stays readable),
encodings (UTF-8, Windows-1251, KOI8-R, no declaration, Windows-1251 mislabelled as UTF-8), `.fbz` and `.fb2.zip`
(same book as the `.fb2`), and bad input: no description (title from the file name), missing binaries and note targets,
malformed XML (read leniently), no text, a truncated FBZ, truncated and byte-flipped copies, 5000 nested sections. Every
block's XPointer resolves back to it.

### MOBI / AZW3 / PalmDOC (`MOBIImportTests`, always run)

Kindle files can't be downloaded for the tests: `scripts/make_mobi_fixtures.py` writes them from scratch into
`Packages/ReaderCore/Tests/Fixtures/MOBI` (all texts made for the tests): the Palm database, record 0 (PalmDOC + MOBI
header + EXTH), text records with multibyte-overlap and TBS trailing entries (a UTF-8 character split across records),
PalmDOC LZ77 and HUFF/CDIC compression (with a phrase that is itself compressed), image records, the NCX index, and
for KF8 the FDST, skeleton and fragment indexes. The fixtures were also checked to unpack with KindleUnpack (the `mobi`
package on PyPI). Covered: detection by content (MOBI, AZW3, combined, PalmDOC, DRM); EXTH title, authors, publisher,
description, date, ISBN, ASIN, subject, language and cover (not repeated in the text); KF7 page breaks as chapters, the
NCX as a nested TOC, `filepos` links (a note link becomes a footnote, chapter links stay links), `recindex` pictures,
emphasis, UTF-8 and Windows-1252; KF8 skeletons and fragments, `kindle:pos` notes and links, `kindle:embed` pictures
and the NCX; a combined file read from its KF8 part, and from its KF7 part when the KF8 tables are damaged; a damaged
KF8-only file; a PalmDOC text; refused files (encrypted MOBI and AZW3, an unknown compression, Print Replica); a
truncated file and copies cut and byte-flipped everywhere. Every block's XPointer resolves back to it. Not covered:
real kindlegen / Calibre output and Amazon downloads (none in the repository).

## 6. Google Drive import (`GoogleDriveTests`, `GoogleDriveStoreTests`, always run, #163)

No Google account or OAuth client is needed: Google is a mock transport and the browser window a stub. See
docs/GOOGLE_DRIVE.md.

- **ReaderCore, Linux** (`GoogleDriveTests`, fixtures in `Packages/ReaderCore/Tests/Fixtures/GoogleDrive`, written
  after the response shapes documented by Google: token answers, `files.get` metadata of an EPUB, an AZW3 that
  Drive calls `application/octet-stream`, a PDF and a Google Doc, and Drive error bodies): the build configuration
  (client ID, reversed-client-ID scheme, unexpanded or invalid values = unconfigured); PKCE (RFC 7636 appendix B
  vector, fresh verifiers); the authorization request (only `drive.file`, `trigger_onepick`, `allow_multiple`,
  `prompt=consent`, `access_type=offline`, the MIME filter, no folder selection); the redirect (`code`,
  `picked_file_ids`, state mismatch, cancel, another scheme, ids that are not Drive ids); token requests
  (form-encoded, no client secret) and answers (refresh token kept on refresh, `invalid_grant` = signed out);
  Drive requests and errors (404, rate limits, denied); the client (refresh before an expired token, one retry
  after a 401, size limit before downloading, sign-out revokes and forgets even offline, nothing contacted
  unasked); duplicate and update detection (`DriveImportLedger`).
- **iPhone app** (`FolitoTests/GoogleDriveStoreTests`, simulator): an unconfigured build offers nothing and
  contacts nobody; picking imports new files through the normal pipeline and keeps the tokens in the (in-memory)
  Keychain; picking again says *already in the library*, a changed file offers *Update*, which replaces the book
  and keeps its collections; a deleted book is imported again; *Check for Updates*; a closed browser window shows
  no alert; sign-out removes the tokens and bookkeeping and keeps the books.
- **UI**: `GoogleDriveUITests` (above) and the audits `testGoogleDriveAudit` / `testGoogleDriveLargestTextAudit`
  (shard `drive`).
- **Not covered**: a real sign-in and Picker session against Google (needs the owner's OAuth client and a Google
  account; see "Checking by hand" in docs/GOOGLE_DRIVE.md).

## Remaining gaps

- Not run against KOReader/crengine itself (no device/emulator): xpointer *fidelity* (e.g. `tbody` insertion, how crengine
  numbers DocFragments for non-XHTML spine items, text offsets in complex inline markup) is only checked via the
  third-party samples above and self-consistency. A KOReader emulator run on the same EPUBs would close this.
- Readest was not run; only the protocol-compatible original server. No HTTPS test (self-signed cert on 7200 is rejected by design),
  no test against the public sync.koreader.rocks.
- LZFSE size, real watchOS memory/time, and Apple's `XMLParser` (libxml2 on Linux via swift-corelibs-foundation differs from Darwin's) are not covered here.
- Text extraction is only checked structurally on the 8 books (no visual comparison with a reference renderer); EPUB 3
  fixed-layout, RTL/vertical Japanese and MathML-heavy books were not tested.
