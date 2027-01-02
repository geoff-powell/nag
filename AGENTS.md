# AGENTS.md

Nag ships on iPhone, Mac, Android and Windows. Package/bundle ID: `com.greenmiststudios.nag`
(Mac: `com.greenmiststudios.nag.mac`). See `README.md` for product behavior and release setup.

## Repo map

- `Packages/NagKit/` Swift package: `NagCore` (platform-independent rules, fully unit tested),
  `NagKit` (Apple framework glue), `NagMCP` (MCP server used by the Mac app).
- `Nag.xcodeproj` with shared schemes `Nag` (iPhone) and `NagMac` (Mac).
  - `Nag/` iPhone app; `NagMac/` Mac menu bar app; `NagWidgets/`, `NagMonitor/`, `NagShieldConfig/`,
    `NagShieldAction/`, `NagFocus/`, `NagIntents/`, `CreateNag/` extensions and intents.
  - `NagUITests/`, `NagMacUITests/` UI tests with seeded throwaway stores.
  - `Config/` xcconfigs, Info.plists, entitlements. `Config/Base.xcconfig` `MARKETING_VERSION` is the
    version for every platform, Android included.
- `shared/` Kotlin Multiplatform rules module `core` (JVM and Android targets, package
  `com.greenmiststudios.nag.core`), a standalone Gradle build that `NagAndroid` and `server` include.
  `commonMain` has no `android.*`/`java.*` imports and returns typed descriptions, not UI text.
- `NagAndroid/` Compose Multiplatform + Material 3 Android app (`app/`), built against `../shared`.
  Paparazzi goldens in `app/src/test/snapshots/images/`.
- `server/` placeholder JVM app for the Kotlin sync server (#85), built against `../shared`.
- `NagWindows/` C# / Windows Forms on .NET 10: `Nag.Core`, `Nag.Windows`, and executable test
  projects `Nag.Core.Tests`, `Nag.Windows.Tests`. Local results go in `NagWindows/VERIFICATION.md`.
- `scripts/` release, TestFlight, version bump, appcast and UI recording scripts.
- `docs/superpowers/specs/`, `docs/superpowers/plans/`, `docs/design/` are committed repo docs.
  ADRs go in `docs/adr/` and are repo docs too. Commit these; the "don't commit agent-generated
  plans" rule does not apply to them.
- `.github/workflows/`: `tests.yml` (Apple), `android.yml`, `kotlin.yml` (`shared` + `server`), `windows.yml`, `deploy.yml`,
  `bump-version.yml`, `retry-unassigned.yml`.

## Build and test

Apple (from the repo root):

```sh
swift test --package-path Packages/NagKit
xcodebuild -project Nag.xcodeproj -scheme Nag -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO -quiet build
xcodebuild -project Nag.xcodeproj -scheme NagMac -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO -quiet build
xcodebuild test -scheme Nag -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.2'
xcodebuild test -scheme NagMac -destination 'platform=macOS' -only-testing:NagMacUITests
scripts/record-ui.sh [test names]   # MP4 + GIF per UI test in build/ui-recordings
```

Default simulator: **iPhone 18 Pro on iOS 27.2**. Screen Time and NFC only work on a real iPhone.

Android (run in `NagAndroid/`, JDK 21, SDK platform 36):

```sh
export ANDROID_HOME=~/Library/Android/sdk
./gradlew :shared:core:jvmTest :app:verifyPaparazziDebug :app:lintDebug :app:assembleDebug   # what CI runs
TZ=UTC ./gradlew :app:verifyPaparazziDebug   # screenshot tests vs committed goldens
TZ=UTC ./gradlew :app:recordPaparazziDebug   # re-record after an intentional visual change
./gradlew :app:installDebug
adb shell am start -n com.greenmiststudios.nag/.MainActivity
```

Review changed PNGs before committing goldens; delete PNGs for renamed or removed cases. CI records
on Linux x86-64, so goldens recorded on macOS may differ.

Shared Kotlin core and server (JDK 21; the shared build needs the Android SDK for its Android target):

```sh
(cd shared && ./gradlew :core:jvmTest :core:assemble)   # shared rules, conformance runner, both targets
(cd server && ./gradlew test)                           # JVM consumer of shared/
```

Windows (from the repo root, needs a Windows machine with the .NET 10 SDK):

```powershell
dotnet build NagWindows/Nag.Windows -c Release --warnaserror
dotnet run --project NagWindows/Nag.Core.Tests -c Release
dotnet run --project NagWindows/Nag.Windows.Tests -c Release
./NagWindows/build.ps1   # build/Nag-win-x64.zip
```

## Running for manual testing

When the user says "run" after a user-visible change, launch it: the `Nag` scheme on the default
simulator and/or the `NagMac` scheme on this Mac, or `installDebug` + `adb shell am start` for Android.

## Feature parity

- Ship every feature on iPhone, Mac, Android and Windows unless the user says otherwise.
- Put shared rules in the cores (`NagCore`, `shared/core`, `NagWindows/Nag.Core`) with tests in
  each, and keep behavior consistent across them. One commit per platform is the usual shape
  (see `git log` for #81).
- Cross-platform conformance fixtures live in `fixtures/core-conformance` (issue #41, ADR 0001). Add a
  fixture for any shared-rule change.

## CI

- Use Linux (`ubuntu-*`) or `windows-latest` runners. Use macOS runners only for Apple builds and
  tests; `tests.yml` already skips the Mac job when only Android, Kotlin, Windows or docs change.
- Release and deploy workflows must be safe to re-run: idempotent uploads, tags and release edits.

## Git, branches and PRs

- Start each feature or follow-up in a new Orca worktree from `origin/main`, unless asked to stack it
  on another PR. Never work in another agent's checkout.
- Branches: `gpowel46/<issue-number>-<slug>`, e.g. `gpowel46/41-kmp-core-spike`.
- Commits and PR titles: lowercase conventional commits with optional scope
  (`feat:`, `fix(android):`, `feat(windows):`, `test(ios):`, `ci:`), optionally ending in `[#n]`.
- PR bodies say `Closes #n`. In a stack, only the top PR carries `Closes #n`.
- Use the `geoff-powell` gh account (`gh auth switch --user geoff-powell`), never `GPOWEL46_ford`.
