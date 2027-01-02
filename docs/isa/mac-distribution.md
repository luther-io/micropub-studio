# Mac updates and distribution

## Ideal state

A Mac user can check for a newer Micropub Studio build, see what changed and download the notarized app. Every verified build of current `main` becomes public automatically so the owner can test it alongside the corresponding iOS TestFlight build.

## Decisions

- Keep the Xcode Cloud workflow for iOS internal TestFlight and macOS notarization. Test the Mac app from the notarized archive.
- Keep the marketing version during a test cycle. [Xcode Cloud increments the build number](https://developer.apple.com/documentation/xcode/setting-the-next-build-number-for-xcode-cloud-builds). The Mac app compares the three numeric version components first and the integer build number second. Publication also requires the build number to increase across marketing versions.
- For example, `0.1.0 (17)` maps to tag `v0.1.0-17` and asset `MicropubStudio-0.1.0-17.zip`. Use the GitHub release marked **Latest**. Each public release gets a unique tag, even when only the build number changes.
- Use Apple frameworks and manual installation. Leave DMG packaging and automatic installation out of this first release.

## Ideal State Criteria

- **mac-distribution/ISC-1** — On a directly distributed Mac build, **Micropub Studio → Check for Updates…** works while signed out. Only an explicit check contacts GitHub. Send no account data or credentials. Only a newer, published, stable release with a matching ZIP in this repository can offer a download. Verify numeric ordering and release selection with `swift test --package-path Packages/MPCMSKit --filter MacUpdate`.
- **mac-distribution/ISC-2** — Show the installed version, the available version, release notes and a manual download for an update. Distinguish a current installation, no published release and a failed check. Leave iOS and the Share extension unchanged. Verify error handling with the package tests and the menu and download on macOS.
- **mac-distribution/ISC-3** — Match a successful Xcode Cloud run on `main` to the requested commit and build. Download its `STAPLED_NOTARIZED_ARCHIVE` via the [artifacts API](https://developer.apple.com/documentation/appstoreconnectapi/get-v1-cibuildactions-_id_-artifacts). Verify bundle identity, versions, Developer ID signature, Gatekeeper assessment and stapled ticket before upload. Exercise mismatched inputs and signature failures.
- **mac-distribution/ISC-4** — On Xcode Cloud success for current `main`, stage a draft with the ZIP, SHA-256 checksum and notes. Verify both uploaded digests and recheck `main` before automatically publishing as stable **Latest**. Reject conflicting tags, drafts and rollbacks. Repeated success events must leave the published release unchanged. Manual runs can verify or draft only. Exercise these paths with `bash ci_scripts/MacRelease/test-prepare.sh`.
- **mac-distribution/ISC-5** — Restrict Apple credentials to the `main` environment branch policy. Keep secrets out of the app, repository and logs. Confirm publication without a per-build approval and test the update on a Mac. Record the source commit, build, release link, download and upgrade results, and continued iOS TestFlight delivery on the issue.
