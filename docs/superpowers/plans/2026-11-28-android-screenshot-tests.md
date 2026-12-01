# Android Screenshot Tests Implementation Plan

> **For agentic workers:** Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox syntax for tracking.

**Goal:** Catch regressions in Nag’s Android Compose UI with a reproducible, CI-enforced screenshot suite.

**Architecture:** Keep Android services and events owned by `MainActivity`; reuse its production Compose layout with inert callbacks and fixed data in JVM snapshots. The Android workflow verifies committed PNGs and publishes diagnostics when comparisons fail.

**Tech Stack:** Kotlin, Compose Material 3, Paparazzi 2.0.0-alpha05.1 (supports AGP 9; confirm against the checkout), JUnit 4, GitHub Actions.

**Spec:** [Android screenshot tests design](../specs/2026-11-28-android-screenshot-tests-design.md)

## Global Constraints

- Start from latest `origin/main`; use existing JDK 21, Gradle wrapper, and Android SDK 36.
- Use real production composables and preserve production UI and behavior; no emulator or Compose Desktop module.
- Use 1.0×/1.5× font scale, fixed time/zone/locale/colors, phone/tablet, and targeted RTL.
- Record and verify under the same Linux renderer setup as CI; commit PNGs directly to Git.

## Review Focus

- Tablet selection must show the list and selected detail together, not two independently captured screens: `tabletSelectionDarkRtl`.
- A phone selection should replace the list while back navigation remains visible: `phoneDetail`.
- An empty state must not hide the create action: `phoneEmpty`.
- The editor must include its actual dialog window, not just an isolated editor body: `phoneEditorDarkLarge`.
- CI failure diagnostics must remain usable without rerunning locally: verify a deliberate mutation and inspect the uploaded report paths.

## Task 1: Wire in Paparazzi and capture production screens

**Files:** Modify `NagAndroid/build.gradle.kts`, `NagAndroid/app/build.gradle.kts`, `NagAndroid/app/src/main/kotlin/dev/nag/android/{MainActivity,NagEditor,NagLinks,AppLocks}.kt`. Create `NagAndroid/app/src/main/kotlin/dev/nag/android/NagScreenContent.kt`, `NagAndroid/app/src/test/kotlin/dev/nag/android/NagScreenshotTest.kt` and PNGs under `NagAndroid/app/src/test/snapshots/images/`.

**Interfaces:** Extract `NagScaffold(title: String, snackbar: SnackbarHostState, actions: @Composable RowScope.() -> Unit, floatingActionButton: @Composable () -> Unit, content: @Composable () -> Unit)` and `NagPaneLayout(hasSelection: Boolean, list: @Composable () -> Unit, detail: @Composable () -> Unit)` from `MainActivity`. Share `NagList(state: NagState, selected: String?, now: Long, zone: TimeZone, onSelect: (String) -> Unit, onClearDone: () -> Unit, onCompletionChange: (Nag) -> Unit)` and expose `NagDetail` with its existing signature. Extract `AppLocksContent(managed: Boolean, apps: List<LockApp>, selection: Set<String>, recorded: Set<String>, message: String?, onChangeLock: () -> Unit, onSelect: (Set<String>) -> Unit, openSettings: () -> Unit)` while retaining `AppLocks` as its controller adapter. Keep the editor’s trailing save callback and pass clock/zone explicitly where dates are rendered.

- [ ] Add Paparazzi and JUnit to `:app`; confirm the plugin exposes `recordPaparazziDebug` and `verifyPaparazziDebug` on Gradle 9.9.2/AGP 9.4.1.
- [ ] Add screenshot cases against the shared UI interfaces before extracting them; attempt verification and confirm the cases cannot pass without the interfaces and goldens:

  | Case | Configuration and visible fixture |
  | --- | --- |
  | `phoneList` | 412dp portrait, light, 1.0×, LTR; populated Now, Coming up, Future, Done, Archived sections |
  | `phoneEmpty` | same device and theme; empty message and create action |
  | `phoneDetail` | same device and theme; a selected overdue nag with completion, snooze, start and back controls |
  | `phoneDetailRtlLarge` | same phone, light, 1.5×, RTL; selected detail action row |
  | `tabletSelection` | 800dp or wider, light, 1.0×, LTR; selected list row and detail with divider |
  | `tabletSelectionDarkRtl` | same tablet, dark, 1.5×, RTL; list and detail reverse sides |
  | `phoneEditorDarkLarge` | same phone, dark, 1.5×, LTR; nonempty edit dialog and visible actions |
  | `phoneSettings` | same phone, light, 1.0×, LTR; notification/exact-alarm controls and fake quiet hours |
  | `tabletLocksDark` | same tablet, dark, 1.0×, LTR; managed app rows with selected and unselected entries plus Digital Wellbeing |

  Use `2025-01-15T12:00:00Z`, `UTC`, `en-US`, deterministic Material palettes, and `CompositionLocalProvider` for direction if layoutlib cannot select RTL independently of locale. Use fixed IDs and avoid device services.
- [ ] Extract the composables without changing markup. Use supplied time and zone for any visible dates, leaving `MainActivity` to supply live values and side effects.
- [ ] Run `./gradlew :app:verifyPaparazziDebug` without goldens and confirm missing-baseline failures. Run `./gradlew :app:recordPaparazziDebug` under Linux and inspect each PNG for the expected UI, including the editor dialog and reversed two-pane layout.
- [ ] Run `./gradlew :app:verifyPaparazziDebug :core:jvmTest :app:testDebugUnitTest :app:lintDebug :app:assembleDebug` on Linux. Record a second time and confirm the tracked baselines do not change.
- [ ] Commit the shared UI, screenshot tests, build config, and baselines together.

## Task 2: Enforce verification in CI and document the loop

**Files:** Modify `.github/workflows/android.yml` and `NagAndroid/README.md`.

**Interfaces:** Uses `:app:verifyPaparazziDebug`, `:app:recordPaparazziDebug`, and their failure artifacts from Task 1.

- [ ] Establish the red check: temporarily change the production empty-state headline, run `./gradlew :app:verifyPaparazziDebug`, confirm `phoneEmpty` fails, inspect the expected/actual/diff output, then revert only that change and rerun to green.
- [ ] Add `:app:verifyPaparazziDebug` to the existing Ubuntu Android workflow without dropping JVM tests, lint, or debug APK build. Add a failure-only artifact for the test report and snapshot diff directories confirmed by the mutation run.
- [ ] Document prerequisites, recording and verification commands, golden paths, when to commit new goldens, where to inspect diffs, and the Paparazzi Android versus Roborazzi Android/Compose Desktop distinction.
- [ ] Run `git diff --check` and review the workflow against the observed report paths; commit workflow and documentation.
