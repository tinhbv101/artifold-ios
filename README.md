<div align="center">

<img src="https://raw.githubusercontent.com/tinhbv101/artifold/main/docs/brand/artifold-icon.svg" width="88" alt="Artifold logo">

# Artifold for iOS

**Your team's HTML pages, in your pocket.**

A native SwiftUI client for the [Artifold server](https://github.com/tinhbv101/artifold):
browse, view, share, comment on and upload pages from an iPhone.

[![License: MIT](https://img.shields.io/badge/license-MIT-b94e28.svg)](LICENSE)
[![iOS 18+](https://img.shields.io/badge/iOS-18%2B-2b2622.svg?logo=apple)](project.yml)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-no%20dependencies-e07a52.svg?logo=swift&logoColor=white)](Artifold)

<img src="screenshots/02-pages-light.png" width="200" alt="Pages, light theme">
<img src="screenshots/03-pages-dark.png" width="200" alt="Pages, dark theme">
<img src="screenshots/04-page-view.png" width="200" alt="Viewing a page">
<img src="screenshots/05-share-sheet.png" width="200" alt="Sharing a page">

</div>

## Features

Everything the web app does:

- **Pages**: my pages, shared with me, team, pinned and trash, with live thumbnails and search.
- **View** a page full screen in a sandboxed web view, or open it in Safari.
- **Share** with teammates as viewer or editor, set team access, or create a public link.
- **Versions**: browse the history and restore an older upload.
- **Comments** and **pins**.
- **Upload** a new page or a new version from Files.
- **Settings**: API keys for Claude Code, and the member whitelist for admins.
- **Sign in with Google** in the system browser (PKCE). The session token lives in the Keychain.

No third-party dependencies.

## Build and run

The Xcode project is generated from `project.yml` and is not checked in. The server URL comes
from `Config/Local.xcconfig` (gitignored).

```bash
brew install xcodegen
cp Config/Local.xcconfig.example Config/Local.xcconfig   # set ARTIFOLD_BASE_URL
xcodegen generate
open Artifold.xcodeproj
```

Run the tests:

```bash
xcodebuild test -project Artifold.xcodeproj -scheme Artifold \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

### Try it without a server

Debug builds read two launch arguments (or `defaults write app.artifold …`):

| Argument | Effect |
|---|---|
| `-ArtifoldMock YES` | Run on built-in mock data. No network; sign-in skips the browser. |
| `-ArtifoldBaseURL http://localhost:8080` | Use a local server instead of `ARTIFOLD_BASE_URL`. |

```bash
xcrun simctl launch booted app.artifold -ArtifoldMock YES
```

## Project layout

```
Artifold/
├── Core/   API client, models, PKCE, Keychain token store, multipart upload
├── UI/     sign-in, pages, page view, share, comments, versions, upload, settings
└── Mock/   URLProtocol stub and mock server (Debug only, also used by the tests)
ArtifoldTests/
Config/     Local.xcconfig.example
```

## How sign-in works

```mermaid
sequenceDiagram
  participant App
  participant Browser as System browser
  participant Server as Artifold server
  App->>Browser: /auth/mobile/start?code_challenge=…
  Browser->>Server: Google sign-in
  Server-->>App: artifold://auth?code=…
  App->>Server: POST /api/v1/auth/token {code, code_verifier}
  Server-->>App: {token, user}
```

The API contract is in the server's
[mobile design](https://github.com/tinhbv101/artifold/blob/main/docs/superpowers/specs/2026-12-07-mobile-apps-design.md).

## TestFlight

Set `DEVELOPMENT_TEAM` in `project.yml`, create the app record for `app.artifold` in App Store
Connect, bump `CURRENT_PROJECT_VERSION`, then **Product › Archive** and upload.

## Related repositories

| Repo | What |
|---|---|
| [artifold](https://github.com/tinhbv101/artifold) | Go server and web app |
| [artifold-ios](https://github.com/tinhbv101/artifold-ios) | SwiftUI app for iPhone (this repo) |
| [artifold-android](https://github.com/tinhbv101/artifold-android) | Kotlin and Jetpack Compose app |

## License

[MIT](LICENSE)
