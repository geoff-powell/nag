# ADR 0002: A top-level shared Kotlin core

- Status: accepted
- Date: 2026-12-31
- Related: [ADR 0001](0001-shared-core-logic.md), issues [#41](https://github.com/geoff-powell/nag/issues/41),
  [#85](https://github.com/geoff-powell/nag/issues/85), [#58](https://github.com/geoff-powell/nag/issues/58)

## Context

ADR 0001 keeps native cores in Swift and C# and shares Kotlin code "where it costs nothing": Android and
a future Kotlin server (#85). Two things got in the way of that:

- The Kotlin core was `NagAndroid/core`, a project inside the Android Gradle build, so a server would
  have to depend on the Android app's build.
- Pure rules still lived in Android app files, written against `java.time`, `android.net.Uri` and
  `android.text.format`: `nag://` link parsing and sharing, status and repeat text, editor day masks
  and schedule defaults, which reminder fires and how notification actions change state, and app-lock
  selection. No other Kotlin consumer could reuse them, and `:core:jvmTest` didn't test them.

## Decision

- The Kotlin core is a standalone Gradle build at `shared/`, with project `:core` and package
  `com.greenmiststudios.nag.core`. `NagAndroid` and `server` include it with `includeBuild("../shared")`
  and depend on `com.greenmiststudios.nag:core`. Each consumer keeps its own Gradle wrapper.
- The module builds `jvm()` and an Android library target (`com.android.kotlin.multiplatform.library`),
  so Android-only adapters can go in `androidMain` if they're ever needed. Apple and Windows targets
  stay deferred, as ADR 0001 decided.
- `commonMain` holds the rules listed above. It doesn't import `android.*` or `java.*` and never reads
  the system clock or zone (ADR 0001 rule 1).
- Rules return typed descriptions (`NagStatus`, `RepeatSummary`, `CompletedDay`, `DaySet`,
  `NotificationAction`, `ShareProblem`) instead of UI text. Each client formats them, so the Android
  app keeps its English strings and localization stays a client concern.
- `server/` is a placeholder JVM app that reads a state file with the shared rules. It proves a
  non-Android consumer builds and runs, and is where #85 starts.
- `spikes/kmp-core` and its `kmp-spike` Windows job are deleted. Its code stays in git history
  (commit `404369f`).

## Consequences

- Android behaviour is unchanged: the move keeps the stored `NagState` format, and the Paparazzi
  goldens pass without re-recording.
- Configuring `shared/` needs an Android SDK because of the Android target, including when only the
  server builds it. GitHub's Ubuntu runners provide one. If that becomes a burden for server work, the
  Android target can move behind a Gradle property.
- CI: `android.yml` runs `:shared:core:jvmTest` through the included build and triggers on `shared/**`.
  The new `kotlin.yml` tests the shared build alone and the server on Linux. `tests.yml` skips the Mac
  job for `shared/` and `server/` changes.
- Swift and C# are untouched. The conformance fixtures stay the parity mechanism across all three
  cores, and the Kotlin runner now lives in `shared/core/src/jvmTest`.
