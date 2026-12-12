# Google Drive import (#163)

On the iPhone, *Library › + › Google Drive* imports books from the user's Google Drive. It is **import only**:
reading progress, bookmarks and read status are never stored in or synced through Drive, and nothing is uploaded.

The feature exists only in builds whose configuration has a Google OAuth client ID (see "Owner setup"). Without
one (fresh clones, CI, forks) the + menu does not offer Google Drive and nothing else changes.

## How it works

1. *Choose Books in Google Drive…* opens Google's sign-in **and file picker** in the system browser window
   (`ASWebAuthenticationSession`, which shares Safari's Google sign-in, so usually only the picker shows). The
   picker allows several files and lists only book MIME types (see "Formats").
2. Google redirects back to Folito with an authorization code and the ids of the picked files
   (`picked_file_ids`). Folito exchanges the code for tokens (OAuth 2.0 with PKCE, no client secret) and keeps
   them in the iPhone Keychain.
3. For each picked file Folito reads its metadata from the Drive API v3
   (`files/{id}?fields=id,name,mimeType,modifiedTime,size`) and:
   - a supported book that is not in the library yet is downloaded (`files/{id}?alt=media`) and goes through the
     normal import (`BookImporter`, then to the watch as usual);
   - a file imported before and unchanged says **Already in your library**;
   - a file imported before that changed in Drive (another `modifiedTime` or size) says **A newer version is in
     Google Drive** with an **Update** button: the newer version is imported and replaces the old book, which keeps
     its collections, read status and per-book sync switch (`LibraryStore.replaceBook`);
   - a folder, a Google Doc or a file in another format says **Not a book format Folito can import**.
4. **Check for Updates** reads the metadata of every book imported from Drive that is still in the library (no
   sign-in needed while the refresh token is valid; nothing is downloaded until *Update*). A file that is gone, or
   no longer accessible, says **No longer available in Google Drive**. There is no background polling.
5. **Sign Out of Google Drive** (confirmed first) revokes the refresh token at Google (best effort), deletes the
   tokens and the Drive bookkeeping. The imported books stay in the library.

The bookkeeping (`DriveImportLedger`, UserDefaults key `googleDrive.ledger`) is one record per imported Drive file:
file id, name, `modifiedTime`, size, the library book's id and the import date. A record whose book was deleted
from the library counts as new, so picking the file again imports it again.

### Design decisions

- **Scope `drive.file` only**, never `drive.readonly`. `drive.file` is a non-sensitive scope (no Google security
  assessment); it gives Folito access only to the files the user picks. `drive.readonly` is a restricted scope.
- **The desktop/mobile Picker, not the JavaScript Picker in a web view.** Google's Picker for desktop and mobile
  apps is part of the OAuth request (`trigger_onepick=true`, `prompt=consent`, optional `allow_multiple` and
  `mimetypes`) and opens in the system browser; Google says it "can no longer be displayed within an embedded
  webview", and Google's OAuth policies refuse sign-in in an embedded `WKWebView` anyway. So there is no
  `WKWebView`, no JavaScript and **no Picker API key**: the flow needs only the OAuth client ID. Each *Choose Books*
  is a new consent with the picker; the new tokens replace the old ones, and access to files picked before is kept.
- **Files, not folders.** Google's documentation does not say that picking a folder with `drive.file` gives access
  to the files inside it, and reports say it does not (only the folder itself). Folito therefore does not ask for
  folder selection (`allow_folder_selection` is not sent); to add a folder's books, the user opens the folder in the
  picker and selects the files (the screen says so).
- **No Google SDK.** OAuth, PKCE and the two Drive calls are a few hundred lines in ReaderCore
  (`Packages/ReaderCore/Sources/ReaderCore/GoogleDrive/`), tested on Linux.
- **No account name.** `drive.file` cannot be combined with other scopes in the picker flow, so Folito does not
  ask for the email or profile and shows no account name.

### Formats

The picker lists the MIME types of every format `BookImporter.supportedFormats` handles (EPUB, KEPUB, TXT, TXTZ,
FB2, FBZ, HTML, HTMLZ, MOBI, AZW3) plus `application/octet-stream`, `application/zip`,
`application/x-zip-compressed`, `application/xml` and `text/xml`, because Drive gives files it does not recognize
(FB2, AZW3, KEPUB, ...) a generic type. A picked file is checked again by name and type
(`DriveBookFiles.format(of:)`), and the importer decides by content, as for any import. Files over 200 MB are
refused before downloading (the same limit as catalog downloads).

### Network hosts

| Host | Used for |
|---|---|
| `accounts.google.com` | Sign-in and the picker, in the system browser window (Google's pages may load their own resources from other Google hosts, such as `docs.google.com`, `apis.google.com` or `ssl.gstatic.com`; that is the browser, not the app) |
| `oauth2.googleapis.com` | `/token` (code exchange, refresh), `/revoke` (sign-out) |
| `www.googleapis.com` | Drive API v3 `files/{id}` (metadata) and `files/{id}?alt=media` (download) |

All HTTPS with system TLS validation; the app's `URLSession` is ephemeral (no cookies, no cache). The full data map
is in `docs/PRIVACY_DATA_MAP.md` (1b-quater); the privacy policy and support pages (docs/site-src) describe it in
all eight languages.

## Owner setup

Nothing here is committed: the client ID goes into the gitignored `Config/Local.xcconfig` (local builds) and a
GitHub Actions secret (release builds).

### 1. Google Cloud project

In the [Google Cloud console](https://console.cloud.google.com/), create a project (or use an existing one) owned
by the developer account.

### 2. Enable the APIs

*APIs & Services › Library*: enable **Google Drive API** and **Google Picker API**.

### 3. OAuth consent screen (Google Auth Platform)

*Google Auth Platform* (formerly *OAuth consent screen*):

- **Branding**: app name *Folito*, user support email, developer contact email; app home page
  `https://folito.app/`, privacy policy `https://folito.app/privacy.html`; authorized domain `folito.app`
  (verify it in Search Console if asked). A logo is optional and makes Google review the branding.
- **Audience**: *External*. While the app is in *Testing*, add the Google accounts that may sign in as test users
  (Google limits refresh tokens of apps in *Testing* to 7 days, so *Check for Updates* then asks to choose books
  again after a week). Publish the app (*In production*) before the App Store release.
- **Data access**: add only the scope `https://www.googleapis.com/auth/drive.file` ("See, edit, create and delete
  only the specific Google Drive files you use with this app"). It is non-sensitive: no security assessment.
  Do not add `drive.readonly` or other Drive scopes.

### 4. OAuth client ID (type iOS)

*Google Auth Platform › Clients › Create client*:

- **Application type**: *iOS*.
- **Bundle ID**: the iPhone app's bundle id, `WR_BUNDLE_ID` (`com.xlahuerta.folito`, or your own from
  `Config/Local.xcconfig`).
- App Store ID and Team ID: optional (fill them in once the app is in the App Store).

Google shows the **Client ID** (`123456789012-abc….apps.googleusercontent.com`) and the **iOS URL scheme**, the
reversed client ID (`com.googleusercontent.apps.123456789012-abc…`). An iOS client has no client secret.

### 5. API key

**None is needed.** The desktop/mobile picker flow is authorized by the OAuth client alone; an API key is only for
the JavaScript Picker in a web page, which Folito does not use (it cannot run in an app's web view). Folito reads
no API key. If the project has keys for other purposes, restrict each one (*Application restrictions*: iOS apps,
the bundle id; *API restrictions*: only the APIs it is for).

### 6. Put the values in the build

| Value | Local builds (Xcode) | Release builds (`release.yml`) |
|---|---|---|
| Client ID | `WR_GOOGLE_CLIENT_ID = 1234…apps.googleusercontent.com` in `Config/Local.xcconfig` (copy `Config/Local.xcconfig.example`) | repository secret **`GOOGLE_OAUTH_CLIENT_ID`** |
| Redirect scheme (optional) | `WR_GOOGLE_REDIRECT_SCHEME =` empty: the reversed client ID is used, which is what Google expects for an iOS client | optional secret **`GOOGLE_OAUTH_REDIRECT_SCHEME`** (leave unset) |

`Config/Base.xcconfig` declares both settings empty; `project.yml` copies them into the Info.plist keys
`FolitoGoogleClientID` / `FolitoGoogleRedirectScheme`, which `GoogleDriveStore.configFromBundle()` reads. A missing
or malformed value (not ending in `.apps.googleusercontent.com`, or a scheme without a period) means "not
configured". No `CFBundleURLTypes` entry is needed: `ASWebAuthenticationSession` catches the redirect itself.
The test workflows (`macos.yml`, `accessibility.yml`) need no secret: UI tests use a placeholder client
(`-UITestingGoogleDrive`) and never contact Google.

### Checking by hand

On a device or simulator with the client ID set: *Library › + › Google Drive › Choose Books in Google Drive…*, sign
in, pick an EPUB and a PDF. The EPUB is added (and sent to the watch); the PDF says it is not a supported format.
Pick the EPUB again: *Already in your library*. Edit or replace the file in Drive (same file, new version), then
*Check for Updates*: *A newer version is in Google Drive*; *Update* replaces the book. *Sign Out of Google Drive*:
the book stays; [Google Account › Security › Third-party connections](https://myaccount.google.com/connections) no
longer lists Folito.

## Code and tests

| Part | Where |
|---|---|
| Configuration, PKCE, authorization URL with the picker, redirect, token requests and answers | `Packages/ReaderCore/Sources/ReaderCore/GoogleDrive/GoogleOAuth.swift` |
| Drive requests, metadata, formats, errors | `…/GoogleDrive/GoogleDriveAPI.swift` |
| Token refresh, revoke, metadata and download (`GoogleDriveClient`, mockable transport) | `…/GoogleDrive/GoogleDriveClient.swift` |
| Duplicate and update detection | `…/GoogleDrive/DriveImportLedger.swift` |
| App store (Keychain, bookkeeping, import, update, sign-out) and the browser window | `iOSApp/Library/GoogleDriveStore.swift` |
| Screen | `iOSApp/Views/GoogleDriveView.swift` |

Tests: `GoogleDriveTests` (ReaderCore, Linux, fixtures in `Packages/ReaderCore/Tests/Fixtures/GoogleDrive`),
`FolitoTests/GoogleDriveStoreTests`, `FolitoUITests/GoogleDriveUITests` and the audits `testGoogleDriveAudit` /
`testGoogleDriveLargestTextAudit`; see docs/TESTING.md, section 6.

## References

- [Overview of desktop and mobile apps (Google Picker)](https://developers.google.com/workspace/drive/picker/guides/overview-desktop)
- [Integrate the Google Picker into desktop and mobile apps](https://developers.google.com/workspace/drive/picker/guides/desktop-mobile-picker)
  (`trigger_onepick`, `allow_multiple`, `mimetypes`, `allow_folder_selection`, `picked_file_ids`; only `drive.file`)
- [Google Picker overview](https://developers.google.com/workspace/drive/picker/guides/overview) (no embedded web view for desktop and mobile)
- [OAuth 2.0 for iOS & desktop apps](https://developers.google.com/identity/protocols/oauth2/native-app) (endpoints, PKCE S256, refresh without client secret, revoke, embedded web views refused)
- [Choose Google Drive API scopes](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) (`drive.file` non-sensitive, `drive.readonly` restricted)
- [Drive API v3 `files.get`](https://developers.google.com/workspace/drive/api/reference/rest/v3/files/get)
