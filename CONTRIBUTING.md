# Contributing to Signa

Start with the [architecture overview](./ARCHITECTURE.md) to find the module and tests for your change.

## Build and Verify

- A Mac with the full Xcode toolchain selected for command-line builds. The hostless tests target macOS 14.0.
- **iOS 26+ and iOS Simulator 26+ SDKs.** The app targets iOS 17.0, but the compiler still needs the newer SDKs to resolve guarded APIs such as `GlassEffectContainer`.
- XcodeGen, SwiftPM, Git and Python 3.

From the repository root, generate the Xcode project:

```sh
xcodegen generate
```

Open `Signa.xcodeproj` in Xcode to work on the app. Edit [`project.yml`](./project.yml), not the generated project, to change targets, sources or build settings.

Choose one verification command:

| Command | What it runs |
| --- | --- |
| `./scripts/verify.sh --quick` | Scans tracked files for private material, then runs all three SwiftPM test suites and hostless `SignaAppTests`. Reuses the generated project and test scheme if present. |
| `./scripts/verify.sh` | Runs the scan and tests, regenerates and checks the project in isolation, compares both generated `Info.plist` files with the working tree, and builds for iOS Simulator. |
| `./scripts/verify.sh --device` | Runs the default checks and also compiles for a generic iOS device. It does not install or launch the app. |

[The script](./scripts/verify.sh) builds in a temporary directory. Both iOS builds use complete Swift concurrency checking and treat Swift warnings as errors. Code signing is disabled; no personal certificate or device is needed. SwiftPM may need network access to fetch uncached dependencies.

## Organize Your Changes

- **Respect module boundaries.** Keep shared models, parsers and validation in SignaCore, native signing and archive creation in SignaEngine, and loopback HTTP and manifest URLs in SignaInstall. Put orchestration in [`SignaApp/App/`](./SignaApp/App/) and views in [`SignaApp/UI/`](./SignaApp/UI/).
- **Keep tests hostless.** Add package tests to each package's `Tests` directory and app logic tests to [`SignaAppTests/`](./SignaAppTests/). Use generated fixtures, temporary storage and test doubles instead of live services or real credentials. Keep UIKit dependencies out of the macOS test target.
- **Check target membership.** The app target includes `SignaApp/` by directory. When adding or moving shared logic, update the `sources` list under `SignaAppTests` in `project.yml` as needed. Check any sources shared with `SignaLiveActivity` too. Regenerate the project before using `--quick` so it picks up new files.
- **Keep UI splits mechanical.** Move whole top-level declarations to sibling files or move unchanged members into extensions of the same type, as in [`AppsTabView+Rows.swift`](./SignaApp/UI/Apps/AppsTabView+Rows.swift). Do not introduce wrapper views. Preserve view identity, state, namespaces, modifier order, row gestures and localization types. Widen access only where a sibling file needs it.
- **Localize new strings.** Update the [string catalog](./SignaApp/Resources/Localizable.xcstrings) for `en`, `zh-Hans` and `ar`. Keep format arguments in order and include the required plural forms.

## Privacy and Licensing

- Never commit Team IDs, personal Bundle IDs, real hardware UDIDs, signing certificates, private keys, passwords or tokens. Exclude `.p12`, `.mobileprovision` and `.ipa` files. Keep local paths, build products and Xcode user settings out of the repository. Redact logs and screenshots before sharing them.
- Review the staged diff and run the checks **after staging new files**. The privacy scan covers tracked files, not untracked files, and does not replace manual review.
- The Signa client is licensed under [GPL-3.0](./LICENSE). Use a clean-room approach: write your own implementation from public specifications and create original artwork. Do not copy another app's code, assets or extracted binaries. Document the origin and license of any new dependency and preserve existing notices, including [SignaEngine's third-party notices](./Packages/SignaEngine/THIRD_PARTY_NOTICES.md).

## Commits and Pull Requests

Make one focused Conventional Commit per change. Use `feat:`, `fix:`, `refactor:`, `perf:`, `test:`, `chore:` or `docs:` as appropriate. **Do not change version or build numbers in routine commits.** Release metadata belongs in a separate release commit.

Describe what changed and why, include a regression test for bug fixes, and list the checks you ran. Distinguish an unsigned build from a test on a physical device.
