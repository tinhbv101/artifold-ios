# Artifold for iOS

SwiftUI app (iOS 18+, bundle ID `app.artifold`) for the `/api/v1` contract of the
[Artifold server](https://github.com/tinhbv101/artifold) (see the [mobile design](https://github.com/tinhbv101/artifold/blob/main/docs/superpowers/specs/2026-12-07-mobile-apps-design.md)). No third-party dependencies.

## Build and test

The Xcode project is generated from `project.yml` and not checked in. The server URL comes from
`Config/Local.xcconfig` (gitignored): copy the example and set `ARTIFOLD_BASE_URL`.

```bash
brew install xcodegen
cp Config/Local.xcconfig.example Config/Local.xcconfig
xcodegen generate
xcodebuild test -project Artifold.xcodeproj -scheme Artifold -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

## Debug options

Debug builds read two launch arguments (or `defaults write app.artifold …`):

- `-ArtifoldBaseURL http://localhost:8080`: use a local server instead of `ARTIFOLD_BASE_URL`.
- `-ArtifoldMock YES`: run on built-in mock data (no network, sign-in skips the browser).

```bash
xcrun simctl launch booted app.artifold -ArtifoldMock YES
```

## Layout

- `Artifold/Core`: API client, models, PKCE, Keychain token store, multipart.
- `Artifold/UI`: screens (sign-in, pages, page view, share, comments, versions, upload, settings, keys, members).
- `Artifold/Mock`: URLProtocol stub and mock server, Debug only; also used by the unit tests.

## TestFlight

Set `DEVELOPMENT_TEAM` in `project.yml`, create the app record for `app.artifold` in App
Store Connect, bump `CURRENT_PROJECT_VERSION`, then Product > Archive and upload.
