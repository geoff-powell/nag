# Shared Kotlin core

`core` is a Kotlin Multiplatform module with Nag's rules for Kotlin clients: recurrence, completion,
snooze, escalation, quiet hours, time windows, task lists, `nag://` links, status and schedule
descriptions, reminder and notification-action decisions, and app-lock selection. It builds a JVM
target and an Android library target. Package: `com.greenmiststudios.nag.core`.

`NagAndroid` and `server` use it as a Gradle included build (`includeBuild("../shared")`) and depend
on `com.greenmiststudios.nag:core`.

## Rules for this module

- `commonMain` doesn't import `android.*` or `java.*`, and never reads the system clock or time zone.
  Callers pass `now` (epoch milliseconds) and a `kotlinx.datetime.TimeZone`.
- User-facing text stays in each client. Rules return typed descriptions such as `NagStatus`,
  `RepeatSummary` and `CompletedDay`, which the client formats.
- Don't change the stored `NagState` JSON format. Existing installs must keep loading.
- When a rule shared with Swift or C# changes, add a case to
  [`fixtures/core-conformance`](../fixtures/core-conformance/README.md).

## Build and test

Use JDK 21. The Android target needs the Android SDK (platform 36), found through `ANDROID_HOME` or
`local.properties`.

```sh
./gradlew :core:jvmTest              # common tests and the conformance runner
./gradlew :core:jvmTest :core:assemble   # what the Kotlin workflow runs
```

From `NagAndroid` or `server`, the same tests run as `:shared:core:jvmTest`.
