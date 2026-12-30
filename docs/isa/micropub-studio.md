# Micropub Studio — ISA

## Ideal State

A fast, friendly, native Apple-only SwiftUI authoring client for iOS and macOS that talks to [Micropub CMS](https://github.com/luther-io/micropub-cms) and any standard IndieAuth/Micropub server (including Micro.blog). The owner can sign in safely with IndieAuth 1.1, write and edit all 6 post types with live split Markdown preview and direct screenshot pasting, manage uploaded media with EXIF/location inspection and inline caption edits, compose offline with idempotent sync retries, and share webpages, photos, videos, or screenshots from the iOS Share Sheet.

## Constraints

- Native SwiftUI + Apple frameworks only (zero third-party dependencies), targeting iOS 27.0+ and macOS 27.0+ with Swift 6 strict concurrency.
- Follow System Light/Dark appearance using Warm Editorial design tokens; never force a color scheme.
- Never commit secrets, OAuth tokens, Apple Team IDs, signing keys, provisioning profiles, or personal domains; never log tokens.
- Keep `MPCMSKit` extension-safe (`APPLICATION_EXTENSION_API_ONLY = YES`) and shared between the main app and Share Extension.
- Preserve the macOS legacy-scrollbar non-oscillation invariant (`dH/dW <= 0`) inside vertical `ScrollView`s using fixed preview/thumbnail stage heights.
- Gate `localhost` and cleartext `http://` sign-in behind an explicit Advanced Setup toggle (`allowLocalhostTesting`, default `false`).

## Decisions

- 2026-12-28 — Built as a native SwiftUI multiplatform app (`MPCMSStudio` + `MPCMSStudioShare` + `MPCMSKit`) instead of React Native for native iOS/macOS craft and zero dependencies.
- 2026-12-28 — Implemented IndieAuth 1.1 + PKCE S256 with Local Loopback (`127.0.0.1`) default callback and optional HTTPS Universal Links.
- 2026-12-29 — Added direct Micro.blog sign-in omitting `me` and unsupported `draft` scope, and decoded Micro.blog `q=source` responses without paging.
- 2026-12-29 — Switched to a Warm Editorial Follow-System palette and made Split live preview the default editor layout with inline media caption editing.
- 2026-12-29 — Fixed macOS `Update Constraints in Window` legacy-scrollbar crashes by enforcing fixed heights (`dH/dW <= 0`) for media stages inside vertical scroll views.
- 2026-12-29 — Upgraded project and package to Xcode 27.3 / Swift 6.4 (`iOS 27.0`, `macOS 27.0`, `MemberImportVisibility`, `NonisolatedNonsendingByDefault`, `InferIsolatedConformances`).
- 2026-12-29 — Added macOS `⌘V` / `⌥⌘V` screenshot & Finder-media pasting (preferring PNG over TIFF and file URLs over Finder icon TIFFs), iOS `PasteButton`, and live preview attachments.
- 2026-12-29 — Split iOS and macOS entitlements (App Groups + Keychain Sharing on iOS, App Sandbox on macOS), added Privacy Manifests and opaque 1024×1024 App Icon for TestFlight, and moved localhost testing + callback controls into Advanced Setup.

## Ideal State Criteria

- **studio/ISC-1** — IndieAuth 1.1 (`indieauth-metadata` + PKCE S256) and legacy discovery reject HTTPS→HTTP downgrades, AS issuer mix-ups, and `localhost` unless `allowLocalhostTesting` is enabled. — eval: test: `swift test --package-path Packages/MPCMSKit --filter "IndieAuth"`
- **studio/ISC-2** — Direct Micro.blog sign-in omits `me` and `draft` scope, and `q=source` decodes Micro.blog posts and media without paging. — eval: test: `swift test --package-path Packages/MPCMSKit --filter "Micro.blog"`
- **studio/ISC-3** — Micropub client supports all 6 post types, minimal JSON update diffs (including inline caption/alt edits), soft delete + undo, and never requests drafts with a read-only token. — eval: test: `swift test --package-path Packages/MPCMSKit --filter "Micropub Client"`
- **studio/ISC-4** — Media pipeline preserves EXIF (with optional GPS stripping), converts HEIC/TIFF to JPEG while keeping PNG/JPEG/WebP/GIF/AVIF untouched, and validates MP4/MOV magic bytes and upload size caps. — eval: test: `swift test --package-path Packages/MPCMSKit --filter "Media"`
- **studio/ISC-5** — Offline draft sync persists uploaded attachment URLs immediately so mid-sync retries never duplicate uploads, preserves original post baselines for offline updates, and rejects path traversal in staged media paths. — eval: test: `swift test --package-path Packages/MPCMSKit --filter "Draft Sync Engine"`
- **studio/ISC-6** — Clipboard media classifier prefers lossless PNG over TIFF for screenshots, attaches Finder media files instead of Finder icon TIFF previews, gates video files on server support, and passes plain text through untouched. — eval: test: `swift test --package-path Packages/MPCMSKit --filter "Clipboard Media Classifier"`
- **studio/ISC-7** — Native Markdown preview parser renders headings, paragraphs, code blocks, quotes, lists, breaks, and images cleanly. — eval: test: `swift test --package-path Packages/MPCMSKit --filter "Markdown Block Parser"`
- **studio/ISC-8** — Shared Keychain access group validation rejects empty, unexpanded `$(...)`, and teamless `.group` strings while accepting `<TEAM_ID>.io.luther.mpcms-studio.shared`. — eval: test: `swift test --package-path Packages/MPCMSKit --filter "KeychainTokenStore"`
- **studio/ISC-9** — iOS Release (`generic/platform=iOS`), iOS Simulator Debug, and macOS Debug build with zero Swift/Clang/actool warnings, opaque 1024×1024 App Icon (`hasAlpha: no`), matching host/extension versions, Privacy Manifests, and platform-split entitlements. — eval: assert: `xcodebuild` builds + `sips` / `plutil` checks
- **studio/ISC-10** — Signed TestFlight iOS Share Sheet shares Safari webpages, Photos items, and screenshots via shared App Group + Keychain without leaving orphaned staged media. — eval: judge: manual verification on physical iOS device via TestFlight

## Status

- studio/ISC-1 — pass — 2026-12-30
- studio/ISC-2 — pass — 2026-12-30
- studio/ISC-3 — pass — 2026-12-30
- studio/ISC-4 — pass — 2026-12-30
- studio/ISC-5 — pass — 2026-12-30
- studio/ISC-6 — pass — 2026-12-30
- studio/ISC-7 — pass — 2026-12-30
- studio/ISC-8 — pass — 2026-12-30
- studio/ISC-9 — pass — 2026-12-30
- studio/ISC-10 — untested
