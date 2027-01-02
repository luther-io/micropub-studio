# Micropub Studio

Native SwiftUI multiplatform (**iOS 27 + macOS 27**, Swift 6.4, zero third-party dependencies) Micropub and IndieAuth 1.1 authoring client built for [Micropub CMS](https://github.com/luther-io/micropub-cms) and standard Micropub servers (including Micro.blog).

*(The Xcode project and app targets are named `MicropubStudio` / `MicropubStudioShare`.)*

## Features

- **IndieAuth 1.1 + PKCE S256**:
  - Automatic HTTP `Link` header and HTML `<link>` discovery (`indieauth-metadata`, `micropub`, plus legacy endpoint fallback) with AS mix-up and HTTPS→HTTP downgrade protection
  - Direct **Sign in with Micro.blog** flow (automatically omits `me` and unsupported `draft` scope)
  - Out-of-the-box **`127.0.0.1` loopback callback** plus optional **HTTPS Universal Links** in **Advanced Setup**
  - Localhost / HTTP development server sign-in gated behind **Settings → Advanced Setup**
  - Multi-site account switching, Keychain token storage (with iOS Keychain Sharing for the Share Extension), and token revocation on sign-out
- **Full Micropub Authoring**:
  - All 6 post types: **Article**, **Note**, **Photo**, **Video** (auto-enabled when server advertises `video`), **Bookmark**, and **Reply**
  - Server drafts (`post-status: draft`), custom slugs (`mp-slug` locked on edit), tag autocomplete (`q=category`), minimal JSON update diffs, soft-delete with **Undo (`undelete`)** toast
  - **Live Split Markdown Preview** (default side-by-side split on macOS/iPad with `⌘⇧P`, Write/Preview toggle on iPhone) with live attachment previews
  - **Screenshot & Clipboard Image Pasting**: paste screenshots (`⌘V` anywhere in the macOS composer including inside `TextEditor`, `⌥⌘V` / Paste button, and iOS `PasteButton`) directly into Media Attachments
  - Warm Editorial Follow-System theme respecting macOS and iOS Light/Dark appearance
- **Media & Video Pipeline**:
  - **EXIF-preserving HEIC/TIFF → JPEG transcoding** (with optional GPS stripping in Settings); PNG/JPEG/WebP/GIF/AVIF pass through untouched
  - **Streaming MP4/MOV uploads up to 90 MB** via temporary multipart files with live progress
  - **Media Library** (`GET /media?q=source`) with thumbnails, associated post links, inline caption/alt editing, video status, EXIF metadata, rights, and location attribution
- **Offline Draft Queue (SwiftData)**:
  - Auto-saves local drafts and queued posts (with staged media) in SwiftData
  - Idempotent retries via `NWPathMonitor` and foreground auto-sync so already-uploaded attachments are never uploaded twice
- **iOS + macOS Share Extension (`MicropubStudioShare`)**:
  - Share Safari webpages, Photos items, videos, or screenshots directly to your site or offline queue via shared App Groups and Keychain

## Project Layout

- `Packages/MPCMSKit/` — Extension-safe Swift 6.4 library (models, IndieAuth 1.1, loopback server, Keychain, Micropub & Media clients, Read Later, on-device `LinkPresentation` page title lookup, EXIF-preserving transcoder, clipboard media classifier, Markdown parser, SwiftData sync engine) + 67 Swift Testing tests
- `Apps/MPCMSStudio/` — Multiplatform SwiftUI app target (`io.luther.mpcms-studio`)
- `Apps/ShareExtension/` — Multiplatform Share Extension target (`io.luther.mpcms-studio.share`)
- `Apps/Config/` — Unified multiplatform entitlements, Info.plists, and optional local signing config (`Signing.xcconfig`)
- `docs/isa/` — Ideal State Artifacts (ISAs) and Ideal State Criteria (ISCs)
- `docs/universal-links.md` — Production HTTPS Universal Link & signing guide

## Running Locally Against Micropub CMS

1. Start [Micropub CMS](https://github.com/luther-io/micropub-cms) locally (`http://localhost:8787`) and create a Site.
2. Open `MicropubStudio.xcodeproj` in **Xcode 27.3+**, select the `MicropubStudio` scheme, and run on **My Mac** or an **iOS 27 Simulator**.
3. Open **Advanced Setup…** on the Sign-In screen (or **Settings → Advanced Setup**) and enable **Allow Localhost & HTTP Dev Servers**.
4. Enter the CMS address (`http://localhost:8787/`) or a Site’s sign-in address (`http://localhost:8787/sites/garden/`), tap **Continue with IndieAuth**, and approve **Read & write** scopes.

## Running Tests & CLI Builds

```bash
# Run MPCMSKit tests
swift test --package-path Packages/MPCMSKit

# Build macOS (app + embedded Share Extension)
xcodebuild build -project MicropubStudio.xcodeproj -scheme MicropubStudio -destination 'platform=macOS'

# Build iOS Simulator (app + embedded Share Extension)
xcodebuild build -project MicropubStudio.xcodeproj -scheme MicropubStudio -destination 'generic/platform=iOS Simulator'
```

## Signing, TestFlight & Share Extension

Unified entitlements (`Apps/Config/MPCMSStudio.entitlements` and `Apps/Config/ShareExtension.entitlements`) and build-setting-managed macOS App Sandbox are preconfigured for TestFlight and Share Sheet sharing:
- **App Groups**: `group.io.luther.mpcms-studio`
- **Keychain Sharing**: `$(AppIdentifierPrefix)io.luther.mpcms-studio.shared`

Copy `Apps/Config/LocalSigning.xcconfig.example` to `Apps/Config/LocalSigning.xcconfig` (gitignored) and set `DEVELOPMENT_TEAM = <TEAM_ID>`, or select your Apple Developer Team on both `MicropubStudio` and `MicropubStudioShare` in Xcode's **Signing & Capabilities** tab before archiving for TestFlight. See [docs/universal-links.md](docs/universal-links.md) to configure HTTPS Universal Links.

## Mac releases

Xcode Cloud delivers iOS builds through internal TestFlight and notarizes the Mac app. When **MicropubStudio | Default** succeeds for the current `main` commit, [Mac release](https://github.com/luther-io/micropub-studio/actions/workflows/mac-release.yml) automatically publishes the verified Mac build as a public stable [GitHub release](https://github.com/luther-io/micropub-studio/releases/latest). A merge can reach users before anyone tests the build on a device.

**Install or update:** Choose **Micropub Studio → Check for Updates…** or download the ZIP from GitHub. To check the download, save its `.sha256` file in the same folder and run `shasum -a 256 -c MicropubStudio-0.1.0-17.zip.sha256` (replace the example version and build). Quit Studio, unzip the app and move it to Applications. Launch it and compare the build number with iOS TestFlight.

The workflow matches the Apple run, branch and commit, then verifies the app and Share extension, Developer ID signature, stapled ticket and Gatekeeper assessment. It stages the ZIP, checksum and notes in a draft, checks GitHub's asset digests and rechecks `main` before marking the release **Latest**. Repeated success events leave an existing stable release for that commit alone. Conflicting tags, drafts and version rollbacks stop publication.

**Troubleshooting:** Re-run the original successful-build status event in Actions after a transient failure. Inspect any partial draft before retrying. If `main` has advanced or the archive expired, use a fresh build. For a manual check, choose **Run workflow** on `main` and enter the build number. This prints the checksum and discards the files unless you select the draft option. Manual runs cannot publish. To pause automatic releases, disable the workflow.

**One-time setup:** Restrict the `mac-release` environment to branch `main` with no required reviewers. Review workflow and release script changes before merging: jobs on `main` can request the environment secrets. Store a dedicated [App Store Connect team API key](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/) there as `ASC_ISSUER_ID`, `ASC_KEY_ID`, and `ASC_PRIVATE_KEY` (full multiline `.p8` contents). Each Apple API request uses a short-lived token scoped to a single GET. The workflow searches the latest 200 builds for the app.

**Local tests:** `swift test --package-path ci_scripts/MacRelease` exercises Apple response fixtures and request signing. `bash ci_scripts/MacRelease/test-prepare.sh` uses real ZIP and checksum tools with simulated GitHub and signing checks. Neither command needs credentials.
