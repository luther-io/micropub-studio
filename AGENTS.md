# Micropub Studio

Native SwiftUI multiplatform client (**iOS 27.0 + macOS 27.0**, Swift 6.4, zero third-party dependencies) for [Micropub CMS](https://github.com/luther-io/micropub-cms) and standard Micropub / IndieAuth 1.1 servers (including Micro.blog).

## Verification

- Package tests: `swift test --package-path Packages/MPCMSKit`
- macOS build: `xcodebuild -project MicropubStudio.xcodeproj -scheme MicropubStudio -configuration Debug -destination 'platform=macOS' build`
- iOS Simulator build: `xcodebuild -project MicropubStudio.xcodeproj -scheme MicropubStudio -configuration Debug -destination 'generic/platform=iOS Simulator' build`
- iOS Release build: `xcodebuild -project MicropubStudio.xcodeproj -scheme MicropubStudio -configuration Release -destination 'generic/platform=iOS' build`

Never run concurrent `xcodebuild` commands against the same `-derivedDataPath`.

## Architecture & Constraints

- **Zero third-party dependencies:** Use Apple SDK frameworks only (`SwiftUI`, `SwiftData`, `AuthenticationServices`, `LinkPresentation`, `PhotosUI`, `UniformTypeIdentifiers`, `ImageIO`, `AVFoundation`, `Network`, `Security`, `Testing`).
- **Keep `MPCMSKit` extension-safe:** `Packages/MPCMSKit` is linked by both `MicropubStudio` and `MicropubStudioShare` (`APPLICATION_EXTENSION_API_ONLY = YES`).
- **No secrets or personal domains:** Never commit Team IDs, signing keys, provisioning profiles, OAuth tokens, or personal domains in code, tests, or docs. Never log access tokens.
- **Warm Editorial Follow-System theme:** Use the `StudioTheme` tokens and asset catalog colors; never hardcode `.preferredColorScheme`.
- **macOS legacy-scrollbar invariant:** Inside vertical `ScrollView`s, keep media/preview stage heights non-increasing with width (`dH/dW <= 0`, i.e., fixed heights rather than width-proportional `.aspectRatio`) to prevent AppKit `Update Constraints in Window` oscillation loops when `AppleShowScrollBars = Always`.
- **Localhost testing is opt-in:** Keep `localhost` / cleartext `http://` sign-in gated behind `allowLocalhostTesting` (default `false`) in **Advanced Setup**.
- **Swift 6.4 strictness:** `MemberImportVisibility`, `NonisolatedNonsendingByDefault`, and `InferIsolatedConformances` are enabled — explicitly import every module used in each file.

## Ideal State Artifacts (ISAs)

Product criteria and constraints live in `docs/isa/*.md` (see [docs/agents/isa.md](docs/agents/isa.md)). Issues live on GitHub (`luther-io/micropub-studio`).
