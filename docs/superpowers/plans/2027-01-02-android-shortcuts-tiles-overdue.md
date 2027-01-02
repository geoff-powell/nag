# Android Shortcuts, Tiles and Overdue Notification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give Android launcher shortcuts, three Quick Settings tiles and an ongoing overdue notification.

**Architecture:** Shared selection rules in `shared/core`; Android glue in `NagAndroid/app` that opens existing
`nag://` routes and reuses `ReminderCommand` notification actions.

**Tech Stack:** Kotlin Multiplatform (commonTest), Android `TileService`, static shortcuts XML, `NotificationCompat`.

**Spec:** `docs/superpowers/specs/2027-01-02-android-shortcuts-tiles-overdue-design.md`

## Global Constraints

- minSdk 26, compileSdk/targetSdk 36. `TileService` subtitle needs API 29; `startActivityAndCollapse(PendingIntent)` is required on API 34+.
- `commonMain` has no `android.*`/`java.*` imports.
- The Lock now tile never turns a lock off.
- CI command: `./gradlew :shared:core:jvmTest :app:verifyPaparazziDebug :app:lintDebug :app:assembleDebug` in `NagAndroid/`.

## Review Focus

- A snoozed or started (work period) nag that's still due must not be the overdue focus, but still counts as due.
- A list nag suppressed by its finished list is neither due nor focus.
- Tapping Lock now with no managed access or an empty selection opens Locks instead of throwing.
- Overdue notification buttons must keep working after the nag is re-alerted (the notification is rebuilt on every store update, so its action link carries the current revision and alert).
- When nothing is overdue the ongoing notification is cancelled.

---

### Task 1: Shared rules

**Files:**
- Create: `shared/core/src/commonMain/kotlin/com/greenmiststudios/nag/core/Surfaces.kt`
- Test: `shared/core/src/commonTest/kotlin/com/greenmiststudios/nag/core/SurfacesTest.kt`

**Interfaces:**
- Produces: `fun NagState.dueCount(now: Long, zone: TimeZone): Int`, `fun NagState.overdueFocus(now: Long, zone: TimeZone): Nag?`,
  `enum class LockTileTap { Engage, OpenLocks }`, `fun lockTileTap(managed: Boolean, recorded: Set<String>, apps: List<LockApp>, selection: Set<String>): LockTileTap`

- [ ] **Step 1: Failing tests** `countsNaggingNags` (future, completed, archived and suppressed-list nags don't count; snoozed and started do),
  `focusesTheOldestOverdueNag` (oldest `due` wins; snoozed-until-future and started-within-workMinutes are skipped; null when none),
  `lockTileOnlyEngages` (Engage when managed, nothing recorded and a selected app is available; OpenLocks when recorded non-empty, unmanaged, or selection empty).
- [ ] **Step 2:** `cd shared && ./gradlew :core:jvmTest` → fails to compile.
- [ ] **Step 3:** Implement with `nagging(nag, now, zone)`; focus excludes `snoozed > now` and `started + workMinutes*60_000 > now`; `lockTileTap` = `Engage` iff `recorded.isEmpty() && canChangeLock(...)`.
- [ ] **Step 4:** `cd shared && ./gradlew :core:jvmTest` → PASS.
- [ ] **Step 5:** Commit `feat(core): rules for due count, overdue focus and lock tile [#16]`.

### Task 2: App shortcuts and Quick Settings tiles

**Files:**
- Create: `NagAndroid/app/src/main/res/xml/shortcuts.xml`, `NagAndroid/app/src/main/kotlin/com/greenmiststudios/nag/Tiles.kt`
- Modify: `AndroidManifest.xml`, `Reminders.kt` (`NagStore.update` refreshes tiles), `AppLocks.kt` (refresh Lock tile after engage/release)

**Interfaces:**
- Consumes: Task 1 rules.
- Produces: `QuickNagTile`, `NagsDueTile`, `LockNowTile : TileService`; `internal fun refreshTiles(context: Context)` (calls `TileService.requestListeningState` for each).

- [ ] **Step 1:** Static shortcuts `add_nag` ("Add nag", `nag://new-nag`) and `nags_due` ("Nags due", `nag://nags`), both `android.intent.action.VIEW` targeting `MainActivity`; `<meta-data android:name="android.app.shortcuts">` on `MainActivity`.
- [ ] **Step 2:** Tiles with `android.permission.BIND_QUICK_SETTINGS_TILE`, `ACTION_QS_TILE`, icon `@drawable/ic_nag`. Quick nag → open `nag://new-nag`; Nags due → label "Nags due", subtitle (API 29+) count or "None", `STATE_ACTIVE` when count > 0, tap opens `nag://nags`; Lock now → `STATE_ACTIVE` when `ManagedAppLock.recorded` non-empty, tap engages when `lockTileTap == Engage` else opens `nag://locks`. Opening uses `startActivityAndCollapse(PendingIntent)` on 34+, `Intent` with `FLAG_ACTIVITY_NEW_TASK` before.
- [ ] **Step 3:** `./gradlew :app:lintDebug :app:assembleDebug` → BUILD SUCCESSFUL.
- [ ] **Step 4:** Commit `feat(android): app shortcuts and quick settings tiles [#16]`.

### Task 3: Overdue notification

**Files:**
- Create: `NagAndroid/app/src/main/kotlin/com/greenmiststudios/nag/OverdueNotification.kt`
- Modify: `Reminders.kt` (make `action` internal; call `OverdueNotification.update` from `NagStore.update` and the FIRE branch), `MainActivity.onResume`

**Interfaces:**
- Consumes: `overdueFocus`, `notificationActions`, `Reminders.action`.
- Produces: `internal object OverdueNotification { fun update(context: Context, state: NagState, now: Long) }`

- [ ] **Step 1:** Channel `nag_overdue` "Overdue nag", `IMPORTANCE_LOW`. Tag `"overdue"`, id 2. Focus null or notifications off → cancel. Otherwise ongoing, `setOnlyAlertOnce`, `setWhen(nag.due)`, `setUsesChronometer(true)`, content "Overdue", content intent to the nag (or its list), actions from `notificationActions` minus `Start`.
- [ ] **Step 2:** `./gradlew :shared:core:jvmTest :app:verifyPaparazziDebug :app:lintDebug :app:assembleDebug` → BUILD SUCCESSFUL.
- [ ] **Step 3:** Commit `feat(android): ongoing notification for the oldest overdue nag [#17]`.
