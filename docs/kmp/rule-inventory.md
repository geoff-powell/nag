# Nag core rule inventory (issue #41)

An inventory of the pure domain rules duplicated across the three clients. It records how each implementation behaves today, with file:line evidence. Nothing here proposes or makes a fix.

| Short name | Implementation | Main files |
| --- | --- | --- |
| Swift | `NagCore` (iPhone, Mac) | `Packages/NagKit/Sources/NagCore/{Models,TaskRules,NagPlanner,LockRules,UnlockEvaluator,NagRequest,TaskMerge,QuietHoursSyncing,SnoozeOptions,SharedStore}.swift` |
| C# | `Nag.Core` (Windows) | `NagWindows/Nag.Core/Models.cs` |
| Kotlin | `:core` commonMain, JVM and Android targets (Android app, `server`) | `shared/core/src/commonMain/kotlin/com/greenmiststudios/nag/core/{Nag,AppLock}.kt` (moved from `NagAndroid/core`) |

Paths below are shortened: `Models.swift:12` means `Packages/NagKit/Sources/NagCore/Models.swift:12`, `Models.cs` is the Windows file, and `Nag.kt` is the Kotlin file.

Evidence labels:

- **tested**: an existing test asserts the behaviour (test file:line given).
- **fixture**: a case in `fixtures/core-conformance` (file and case name given) ran against the implementation.
- **code**: read directly from the implementation; no test covers it.
- **inferred**: reasoned from platform API documentation, not executed. Treat as unverified until a test exists.

---

## 1. Repeat kinds and next occurrence

| Aspect | Swift | C# | Kotlin |
| --- | --- | --- | --- |
| Kinds | `never, daily, weekdays, weekly, custom, everyNDays, monthly` (`Models.swift:6-14`) | `Once, Daily, Weekdays, Weekly` (`Models.cs:6`) | `Once, Daily, Weekdays, Weekly, Custom, EveryDays, Monthly` (`Nag.kt:10`) |
| Time type | `Date` (instant) plus caller-supplied `Calendar` (`TaskRules.swift:20`) | `DateTime Due` local wall clock, no zone stored (`Models.cs:14-15`); `now` converted with `DateTimeOffset.LocalDateTime` (machine zone) | `Long` epoch ms plus caller-supplied `kotlinx.datetime.TimeZone` (`Nag.kt:26`) |
| Anchor for time of day / weekday | Current occurrence `startAt`, which moves on every completion (`TaskRules.swift:22-24, 44-45, 61-62`, `143-147`) | Current `Due` (`Models.cs:71, 81`) | Fixed `schedule.anchor`; `due` moves but the anchor does not (`Nag.kt:28, 32, 56`) |
| Next occurrence entry point | `NagTask.occurrence(after:calendar:)`, strictly after (`TaskRules.swift:138-149`) | Inline in `Complete` (`Models.cs:63-90`) | `Schedule.next(after, zone)`, strictly after (`Nag.kt:26-62`) |
| Early completion of a repeating nag | Allowed for today's occurrence: `canComplete` = `startAt < endOfDay(now)` (`TaskRules.swift:224-226`); next = occurrence after `max(now, startAt)` (`:257`). tested `NagCoreTests.swift:218` | **Throws** `InvalidOperationException("not due yet")` if `Due > now` (`Models.cs:72`) | Allowed if `due < start of tomorrow` (`Nag.kt:108-112`); next = `next(max(now, due))` (`Nag.kt:116`). code |
| Late completion / missed occurrences | Skipped: occurrence after `max(now, startAt)` (`TaskRules.swift:257`). tested `NagCoreTests.swift:229`, `:516`, `:682` | Skipped: daily/weekdays restart from `now.Date + Due.TimeOfDay` (`Models.cs:81-83`); weekly jumps whole weeks (`:75-77`). tested `Program.cs:13-25` | Skipped: searches forward from `max(now, due)` (`Nag.kt:116`). tested `NagRulesTest.kt:23` (monthly) |
| `complete` on a one-off | Sets `completedAt` (`TaskRules.swift:261`); `complete` itself only guards archived (`:239`), callers check `canComplete` | `Finished = true` (`Models.cs:67`) | `completed = true` when `next == null` (`Nag.kt:117`); guarded by `canComplete` (`:115`) |
| No next occurrence found | Falls back to `base + 86_400 s` (`TaskRules.swift:258-259`) | n/a (loops always terminate) | Marks the nag `completed = true` (`Nag.kt:117`), e.g. `Custom` with empty `slots` (code) |
| Weekday numbering | `Calendar` weekday, 1 = Sunday ... 7 = Saturday (`Models.swift:48`, `TaskRules.swift:13`) | `DayOfWeek` enum (`Models.cs:82`) | ISO, 1 = Monday ... 7 = Sunday (`Nag.kt:52, 55`; editor labels `NagEditor.kt:29`) |
| Weekdays rule | weekday in `2...6` (`TaskRules.swift:13`). tested `NagCoreTests.swift:198` | skip Sat/Sun (`Models.cs:82`). tested `Program.cs:18` | `isoDayNumber <= 5` (`Nag.kt:55`) |
| Weekly rule | same weekday as `startAt` (`TaskRules.swift:14, 24`). tested `NagCoreTests.swift:204` | `Due` + whole weeks (`Models.cs:73-78`). tested `Program.cs:22` | same weekday as `anchor` (`Nag.kt:56`) |
| Search window | 15 days for daily/weekdays/weekly (`TaskRules.swift:26`), 9 days per custom time (`:84`) | unbounded `while` (`Models.cs:77, 82`) | 8 days, offsets `0..7` (`Nag.kt:50`) |
| Every N days | Grid from `startOfDay(startAt)`, ceil to next multiple (`TaskRules.swift:38-55`); `repeatEvery` clamped 1...365 (`Models.swift:282, 316`). tested `NagCoreTests.swift:654-690` | not supported | Grid from `anchor` date, floor then `+intervalDays` (`Nag.kt:34-40`); no guard: `intervalDays = 0` divides by zero (`Nag.kt:36`, code) |
| Monthly | Iterates up to 24 months from `startAt`'s month; day = `min(monthDay, daysInMonth)` (`TaskRules.swift:57-74`). tested `NagCoreTests.swift:698-726`, `Milestone1Issue11Tests.swift:63` | not supported | Tries the month of `after` and the next one; day = `min(monthDay, daysInMonth)` (`Nag.kt:41-49`). tested `NagRulesTest.kt:21-23` |
| Monthly default day | Day of `startAt` (init uses `Calendar.current`, `Models.swift:283`; decode uses UTC, `:317-321`). tested `NagCoreTests.swift:619` | n/a | `monthDay = 1` (`Nag.kt:23`); the Android editor fills it from the anchor day (`NagEditor.kt:128-132`) |
| Custom slots | `NagTime{id, minute, weekdays}`; earliest across times (`TaskRules.swift:81-94, 141`); valid if non-empty and `0..<1440` (`:78, 130`). tested `NagCoreTests.swift:489` | not supported | `Slot{minute, days}`; earliest across slots (`Nag.kt:16, 54, 59`); no validation in core |
| Custom start alignment | `alignStartToSchedule` moves `startAt` to next time after `now` when times change (`TaskRules.swift:153-160`) | n/a | `save` sets `due = next(now)` for new or changed `Custom` schedules (`Nag.kt:165-166`) |

### DST behaviour

| Case | Swift | C# | Kotlin |
| --- | --- | --- | --- |
| Normal day across a DST change | Wall clock kept (`date(bySettingHour:)` / `date(from:)`). tested for everyNDays and monthly in Europe/London (`NagCoreTests.swift:669, 719`) | Wall clock kept (pure `DateTime` arithmetic). tested indirectly; instants for snooze/last-notified tested across DST (`Program.cs:92-108`) | Wall clock kept (`LocalDateTime.toInstant(zone)`). tested America/New_York (`NagRulesTest.kt:27-31`) |
| 02:30 occurrence on a spring-forward day | **fixture** (`recurrence.json`, "a time skipped by spring forward" and "the day after a skipped time"): `date(bySettingHour:)` gives 03:00. The next occurrence reads hour and minute from the moved `startAt` (`TaskRules.swift:22-23`), so the nag stays at 03:00 from then on. Custom times keep their own `minute`, so they would return to 02:30 (code). Monthly uses `calendar.date(from:)` (`:71`); unverified. | **fixture**: `Due` keeps the nonexistent local 02:30. Converted with the standard offset it is 03:30 EDT; the next day returns to 02:30. **inferred**: `Due <= now.LocalDateTime` (`Models.cs:30`) first becomes true at 03:00 local, and overdue is a wall-clock difference (`Models.cs:38`), so at 03:00 it reads 30 minutes overdue. | **fixture**: kotlinx-datetime shifts a gap time forward by the gap length, giving 03:30. The anchor is fixed (`Nag.kt:28, 32`), so the next day returns to 02:30. |
| 01:30 occurrence on a fall-back day | **fixture**: the first (EDT) 01:30. | **fixture**: `Due` is a local 01:30 with no offset, read as the second (EST) 01:30. **inferred**: it becomes outstanding at the first 01:30 by wall clock. When the clock falls back to 01:00, `Due <= now.LocalDateTime` is false again, so the nag stops being outstanding (and `Complete` would throw, `Models.cs:72`) for about 30 minutes. | **fixture**: the first (EDT) 01:30. |

### Differences

- Only Swift and Kotlin support `custom`, `everyNDays`, `monthly`. C# has four kinds.
- C# forbids early completion of repeating nags; Swift and Kotlin allow completing today's occurrence ahead of time.
- Weekday numbers differ: Swift `NagTime.weekdays` is Sunday = 1, Kotlin `Slot.days` is Monday = 1. The same JSON number means a different day.
- Swift derives time of day from the moving `startAt`; Kotlin from a fixed `anchor`. This matters after DST gaps (Swift drift, shown by a fixture) and after edits.
- "No next occurrence" handling: Swift adds 24 h, Kotlin marks the nag completed.
- Default monthly day: Swift = start day, Kotlin core = 1.
- Kotlin core has no schedule validation (`intervalDays`, slot minutes, empty slot days); Swift clamps on init and decode.
- The three disagree on a nonexistent spring-forward time: 03:00 (Swift) vs 03:30 (C# as an instant, Kotlin).

---

## 2. Escalation interval

| Aspect | Swift | C# | Kotlin |
| --- | --- | --- | --- |
| Location | `Escalation.interval(base:overdue:)` (`NagPlanner.swift:30-35`) | `Reminder.NotificationInterval(now)` (`Models.cs:36-45`) | inline in `Nag.reminder` (`Nag.kt:136-142`) |
| Units | seconds, `Double` | minutes, `double` | milliseconds, `Long` |
| Base | `max(1, intervalMinutes) * 60` (`NagPlanner.swift:178`), then `max(60, base)` (`:31`) | `IntervalMinutes` (Validate enforces 1...1440, `Models.cs:94`) | `interval * 60_000`, no clamp (`Nag.kt:136`) |
| Steady | `base` (min 60 s) | `IntervalMinutes` | `base` (no floor; `interval = 0` gives 0 ms) |
| Gentle | `max(60, base/2, base * 0.75^steps)`, step 3600 s (`NagPlanner.swift:7, 15, 23, 34`) | `max(1, max(I/2, I * 0.75^floor(overdue/60)))` min (`Models.cs:42`) | `max(60_000, base/2, (base * 0.75^steps).toLong())`, step 3_600_000 ms (`Nag.kt:140`) |
| Relentless | `max(60, 60, base * 0.5^steps)`, step 1800 s (`NagPlanner.swift:8, 16, 24, 34`) | `max(1, I / 2^min(30, floor(overdue/30)))` min (`Models.cs:41`) | `max(60_000, (base * 0.5^steps).toLong())`, step 1_800_000 ms (`Nag.kt:141`) |
| Step rounding | `floor` (`.rounded(.down)`, `:33`) | `Math.Floor` | integer division (floor for non-negative) |
| Result rounding | repeating trigger `Int(...rounded())` seconds (`NagPlanner.swift:191`) | none (double minutes) | `.toLong()` truncation; `base/2` integer division |
| Overdue measured from | `task.startAt` (occurrence start), ignoring snooze and work window: `now - startAt` for repeating (`:189`), `fire - startAt` for one-offs (`:353`) | `now.LocalDateTime - Due` (wall clock, `Models.cs:38`) | `(lastAlert ?: nagStart) - nagStart`, where `nagStart = max(due, snoozed, workEnd)` (`Nag.kt:134-137`) |
| Evaluated at | the previous fire time (one-offs, `:353-355`) or now (repeating) | the current check time `now` | the last alert time |
| Next fire | `fire + interval` (`:355`), then quiet-hours deferral (`:348`) | poll: notify when `now - LastNotified >= interval` (`Models.cs:53-54`) | `max(nagStart, lastAlert + delay, now)` then quiet deferral (`Nag.kt:143-145`) |
| Started (working) nags | Check-ins use `steady` (`NagPlanner.swift:190, 354`). tested `NagCoreTests.swift:393` | no start concept | No check-in mode; after `workEnd` the normal escalation runs from `workEnd` (`Nag.kt:134-141`) |
| Tests | `NagCoreTests.swift:729-756` | `Program.cs:54-59, 66-71` | `NagRulesTest.kt:60-68` |

### Differences

- Same factors (0.75/h, 0.5/30 min) and floors (gentle half, 60 s) everywhere, but the overdue origin differs: occurrence start (Swift), wall-clock `Due` (C#), `nagStart` including snooze end and work window (Kotlin). After a snooze, Kotlin restarts the curve; Swift does not.
- C# measures overdue in local wall time, so it is off by one hour across a DST change (inferred).
- Kotlin steady has no one-minute floor and no base clamp; Swift clamps the base to 60 s.
- Swift switches to steady check-ins while a nag is started; Kotlin and C# do not.

---

## 3. Snooze

| Aspect | Swift | C# | Kotlin |
| --- | --- | --- | --- |
| Eligibility | `isOutstanding(now) && snoozesLeft > 0` (`TaskRules.swift:232-234`); outstanding = not archived, not finished, `startAt <= now` (`:174-176`) | `Outstanding && !Snoozed && SnoozeCount < MaxSnoozes` (`Models.cs:57`) | `!archived && !completed && due <= now && (limit == null || snoozes < limit)` (`Nag.kt:106`) |
| Limit type | `maxSnoozes: Int?`, `nil` = unlimited (`Models.swift:92`) | `MaxSnoozes: int`, required, 0...100 (`Models.cs:20, 94`); no unlimited | `snoozeLimit: Int?`, `null` = unlimited (`Nag.kt:91`) |
| Default limit | `3` for new styles (`Models.swift:105`); **`nil` (unlimited) when the key is missing on decode** (`:131`) | `3` (`Models.cs:20`) | `null` (unlimited) (`Nag.kt:91`) |
| Re-snooze while snoozed | Allowed; replaces `snoozedUntil` from `now` (`TaskRules.swift:300`). tested `NagCoreTests.swift:235` | Forbidden (`Models.cs:57`) | Allowed (`Nag.kt:106, 124`) |
| Effect | `snoozedUntil = now + minutes`, `snoozeCount += 1`, `updatedAt = now` (`TaskRules.swift:298-304`) | `SnoozeCount++`, `SnoozedUntil = now + SnoozeMinutes`, `LastNotified = null` (`Models.cs:59-61`) | `snoozed = now + minutes`, `snoozes + 1`, `lastAlert = null`, `revision + 1` (`Nag.kt:124-125`) |
| Length choices | Per-nag `snoozeMinutes` plus fixed global 5/15/60 (`SnoozeOptions.swift:2-6`) | Per-nag `SnoozeMinutes` only | Per-nag plus 5/15/60 in the app (`MainActivity.kt:365`) |
| Refusal signal | returns `false`, no mutation. tested `Milestone1Issue9Tests.swift:6` | throws `InvalidOperationException`. tested `Program.cs:40` | returns `this` unchanged (no signal) |
| Reset on completion | `snoozedUntil = nil`, `snoozeCount = 0` (`TaskRules.swift:251-252`) | `SnoozeCount = 0`, `SnoozedUntil = null`, `LastNotified = null` (`Models.cs:87-89`) | `snoozed = null`, `snoozes = 0`, `lastAlert = null` (`Nag.kt:117-118`) |
| Reset on edit | when `startAt` moves (`NagRequest.swift:182-186`) | when `Due` or `Repeat` changes, also `Finished = false` (`Editors.cs:55-56`, `MainWindow.cs:218-219`) | when `schedule` changes (`Nag.kt:164-169`) |
| Archived | not snoozable (via `isOutstanding`) | not snoozable (via `Outstanding`) | not snoozable |
| Snoozed nag still "due"? | yes (`isOutstanding` ignores snooze, `TaskRules.swift:173`) | yes for `Outstanding`, but `Status` reports `Snoozed` (`Models.cs:34-35`). tested `Program.cs:35` | yes (stays in `now` group, `Nag.kt:155`) |

### Differences

- Default limit: 3 (Swift new, C#) vs unlimited (Kotlin, and Swift payloads without the key).
- C# cannot express unlimited snoozes and forbids re-snoozing while snoozed.
- Three refusal styles: Bool, exception, silent no-op.

---

## 4. Quiet hours

| Aspect | Swift | C# | Kotlin |
| --- | --- | --- | --- |
| Model | `QuietHours{enabled, startMinute, endMinute}`, default 22:00-08:00 disabled (`Models.swift:557-567`) | `Settings{QuietEnabled, QuietStartHour, QuietEndHour}`, default 22-8 (`Models.cs:115-117`) | `QuietHours{start, end}` minutes; `null` = disabled (`Nag.kt:66`, `NagState.quiet` `:150`) |
| Granularity | minute | hour (validated 0...23, `Models.cs:136`) | minute |
| Equal start/end | inactive (`NagPlanner.swift:46`) | never quiet (`Models.cs:121`) | no deferral (`Nag.kt:68`); Android editor rejects it (`NagEditor.kt:214`) |
| Across midnight | `start > end`: `minute >= start || minute < end` (`NagPlanner.swift:51-53`). tested `NagCoreTests.swift:874` | same on hours (`Models.cs:122-123`). tested `Program.cs:47-53` | checks today's and yesterday's window (`Nag.kt:72-76`). tested `NagRulesTest.kt:33-42` |
| Interval | `[start, end)` | `[start, end)` | `[start, end)` |
| Deferral | `nextAllowed` returns today's end, or tomorrow's if already past (`NagPlanner.swift:57-62`); applied to every planned fire (`:306, 317, 348`); repeating notifications suppressed while quiet (`:188`) | No deferral time: `ShouldNotify` is false while quiet and the reminder panel hides (`Models.cs:53-54`, `MainWindow.cs:353`); next poll after the window notifies | `defer` returns the window-end instant (`Nag.kt:67-78`) |
| Sync | Last-writer-wins with deterministic tie-break (`QuietHoursSyncing.swift:24-33`) | none | none |

### Differences

- C# is hour-granular; Swift and Kotlin are minute-granular.
- Enabled flag vs nullable object (Kotlin).
- Only Swift syncs quiet hours.
- Fall-back night, window 22:00 to 01:30, at the second 01:15 (**fixture**, `quiet-hours.json`): Swift says quiet until 01:30 the *next* day, about 24 hours, because `nextAllowed` picks the first 01:30, finds it past and adds a day (`NagPlanner.swift:57-62`). Kotlin says not quiet, because `defer` also picks the first 01:30 (`Nag.kt:73-76`). Intended: quiet until the second 01:30, 15 minutes later.
- Spring-forward night, window ending at the nonexistent 02:30 (**fixture**): Swift ends at 03:00, Kotlin at 03:30.

---

## 5. Task status and grouping

Swift's grouping is not in `NagCore`: it is duplicated in the app targets as `NagGroups` (`Nag/Views/Nags/NagListView.swift:283-311`) and `MacNagGroups` (`NagMac/Views/MenuBarView.swift:184-210`).

| Group / status | Swift | C# | Kotlin |
| --- | --- | --- | --- |
| Archived | `isArchived` first (`NagListView.swift:292`) | `Archived` first (`Models.cs:35`) | `archived` (`Nag.kt:154, 159`) |
| Due / now | `isOutstanding`: `startAt <= now` (`TaskRules.swift:174-176`) | `Due` when `Outstanding` and not snoozed (`Models.cs:30, 35`) | `!completed && due <= now` (`Nag.kt:155`) |
| Snoozed | not a group; still in `now` (row styling only) | separate `Snoozed` status (`Models.cs:34-35`) | not a group; still in `now` |
| Done | finished one-off, or `lastCompletedAt` is today in `calendar` (`NagListView.swift:296`) | `Finished` one-offs only (`Models.cs:35`); a repeating nag completed today shows `Upcoming`/`Future` | `completed`, or `lastCompleted` is today in `zone` (`Nag.kt:156`) |
| Future | `startAt - now > 24 h` (instant) (`TaskRules.swift:179-184`). tested `NagArchiveTests.swift:55` | `Due - now.LocalDateTime > 24 h` (wall clock) (`Models.cs:31-33`). tested `Program.cs:26-34` | `due - now > 24 h` (ms) (`Nag.kt:157, 195`). tested `NagRulesTest.kt:85-94` |
| Upcoming / later | otherwise | otherwise (`Upcoming`) | otherwise |
| Sort | now/later/future by `startAt`; done by `lastCompletedAt` desc | n/a (status string only) | same as Swift (`Nag.kt:158-159`) |

### Differences

- Kotlin matches Swift (its test is named `groupsFollowAppleOccurrenceStatus`, `NagRulesTest.kt:70`).
- C# has no "done today" for repeating nags and adds a `Snoozed` status.
- C# future horizon uses wall-clock subtraction (one hour off across DST, inferred).
- Swift's grouping lives in two app files, not in the shared package.

---

## 6. Lock and unlock evaluation

| Aspect | Swift | C# | Kotlin |
| --- | --- | --- | --- |
| Model | `LockProfile` with `status: off / locked(session) / unlocked(session, until)`, triggers `manual/schedule/nags/focus` (`Models.swift:435-528`) | `AppLock{Enabled, WhileDue, Until, EmergencyUntil, Executables}` (`Models.cs:100-111`) | No lock rule in core |
| Activation | manual; schedule window (`LockRules.swift:24-36, 128-151`); Focus filter (`:156-178`); `lockWhileNagsDue` when any nag `isOutstanding` and not paused (`:237-240`) | `Enabled && !(EmergencyUntil > now) && (WhileDue ? any Outstanding : Until > now)` (`Models.cs:109-110`). tested `Program.cs:76-86` | Android lock is a manual toggle in the app (`AppLocks.kt:54-64`) |
| Snoozed nags keep lock on | yes (`isOutstanding`) | yes. tested `Program.cs:76-80` | n/a |
| Unlock requirements | `completeTasks`, `clearDueNags`, `scanKey`, `walk`, `wait`, `typePhrase` (`Models.swift:410-423`); evaluated in `UnlockEvaluator.status` (`UnlockEvaluator.swift:69-120`) | none; lock ends when nothing is outstanding or `Until` passes | n/a |
| `completeTasks` satisfied | one-off: `completedAt != nil`; repeating: `startAt >= endOfDay(now)` (`TaskRules.swift:219-221`) | n/a | n/a |
| Auto unlock | `autoUnlock && isLocked && requirements non-empty && allMet` (`UnlockEvaluator.swift:41-44`); timed reopen if session-bound requirements and `unlockMinutes` (`LockRules.swift:91-98`) | implicit | n/a |
| Emergency unlock | `status = off`, auto-lock paused 1 h (`LockRules.swift:113-116`); quota `emergencyUnlocksPerMonth` (default 3) per calendar month (`Models.swift:708-711`) | `EmergencyUntil = now + 5 min`, no quota (`MainWindow.cs:248`) | n/a |

`AppLock.kt` (`AppLock.kt:4-24`) is an OS adapter, not a domain rule: it records the package set before calling `DevicePolicyManager.setPackagesSuspended` and keeps failed restores for retry (tests `AppLockTest.kt:7-28`; caller `AppLocks.kt:72-80`).

### Differences

- Swift has a full lock state machine; C# has a stateless predicate; Kotlin has none.
- Emergency unlock: 1 h auto-lock pause with a monthly quota (Swift) vs 5 min with no quota (C#).

---

## 7. Request validation and merge

| Aspect | Swift | C# | Kotlin |
| --- | --- | --- | --- |
| Validation | `NagRequest.validateRanges` + title + schedule (`NagRequest.swift:115-118, 155, 196-212`): interval 1...1440, repeatEvery 1...365, monthDay 1...31, snooze 1...1440, limit >= 0 | `Reminder.Validate` (`Models.cs:91-97`): title 1...200 chars, notes <= 10000, interval 1...1440, snooze 1...1440, max snoozes 0...100; store-level duplicate IDs, quiet hours, lock paths (`:132-145`) | None in core. App editor (`NagEditor.kt:119-138`): title non-blank, everyDays 1...3650, monthDay 1...31, interval 1...1440, snooze 1...1440, limit 0...1000, work 1...1440 |
| Save | `NagState.save`: trim title, stamp `updatedAt`, keep `archiveStatus`, reset snooze/started if `startAt` moved (`NagRequest.swift:176-192`) | editor mutation in UI (`MainWindow.cs:210-220`) | `NagState.save`: new or changed schedule resets progress and recomputes `due`; else keeps progress; `revision + 1`; keeps `archived` and `lastCompleted` (`Nag.kt:162-179`) |
| Upsert by source | `source` + `externalID` (`NagRequest.swift:109-111, 122`) | none | `source`/`externalId` fields exist (`Nag.kt:93-94`); matching in app (`NagLinks.kt`, unverified detail) |
| Merge / sync | `TaskMerge.merge`: newest `updatedAt` wins, keeps later completions, archive by `changedAt`, undo handling, 30-day tombstones (`TaskMerge.swift:16-86`) | none | none (`revision` only drives notification cancellation, `Reminders.kt:35-37`) |

### Differences

- Range mismatches: every-N-days 365 (Swift) vs 3650 (Android editor); snooze limit unbounded (Swift) vs 100 (C#) vs 1000 (Android).
- Kotlin core accepts any values; validation exists only in the Android UI.
- Only Swift merges across devices.

---

## 8. Persisted model shapes

### Storage

| | Swift | C# | Kotlin |
| --- | --- | --- | --- |
| Location | App group container `Nag/state.json`, fallback Application Support `Nag/state.json` (`SharedStore.swift:12, 25-32`); also `history.json` | `%LOCALAPPDATA%\Nag\windows-state.json` or `NAG_WINDOWS_HOME` (`Program.cs:13-14`, `Models.cs:155`) | `SharedPreferences("nags")` key `"state"` (`Reminders.kt:21-28`); locks in `SharedPreferences("app-lock")` (`AppLocks.kt:32`) |
| Codec | `JSONEncoder` default, `.sortedKeys` (`SharedStore.swift:98-99`); iCloud sync also default `JSONEncoder` (`NagKit/CloudTaskSync.swift:44, 58`) | `System.Text.Json`, indented, enums as strings (`Models.cs:150-154`); `[JsonRequired]` fields | `kotlinx.serialization` default `Json` (`Nag.kt:181-184`): defaults omitted (`encodeDefaults = false`), unknown keys ignored (`ignoreUnknownKeys = true`), unknown enum values rejected |
| Date encoding | `Double` seconds since 2001-01-01 UTC (`.deferredToDate`) | `Due`: ISO 8601 `DateTime` (offset present only for `Kind = Local/Utc`; which kind the editor produces is unverified); others: ISO 8601 `DateTimeOffset` with offset. tested `Program.cs:154-165` | `Long` epoch milliseconds |
| IDs | `UUID` (uppercase string) | `Guid` (lowercase string) | `String` |
| Unknown or corrupt data | Unknown enum values fall back (`Models.swift:37-40, 441-444`); unreadable file backed up and replaced with empty state (`SharedStore.swift:81-91`) | Load throws, file untouched (`Models.cs:156-163`). tested `Program.cs:125-146` | `decode` throws (code) |
| Versioning | per-field `decodeIfPresent` defaults, legacy `repeatRule` + `repeatKind` (`Models.swift:28-34, 314-315, 347-348`) | `Version == 1` (`Models.cs:128, 134`) | none |

### Task field map

| Concept | Swift `NagTask` | C# `Reminder` | Kotlin `Nag` |
| --- | --- | --- | --- |
| id | `id` UUID | `Id` Guid | `id` String |
| title / notes | `title`, `notes` | `Title`, `Notes` | `title`, `notes` |
| current occurrence | `startAt` Date | `Due` DateTime (local) | `due` Long |
| schedule anchor | (uses `startAt`) | (uses `Due`) | `schedule.anchor` Long |
| repeat | `repeatRule` (legacy-safe) + `repeatKind`, lowercase (`never`...) | `Repeat` `"Once"`... | `schedule.repeat` `"Once"`... |
| every N | `repeatEvery` (default 2) | n/a | `schedule.intervalDays` (default 1) |
| month day | `monthDay` | n/a | `schedule.monthDay` (default 1) |
| custom times | `times[{id, minute, weekdays (Sun=1)}]` | n/a | `schedule.slots[{minute, days (Mon=1)}]` |
| interval | `style.intervalMinutes` (15) | `IntervalMinutes` (15) | `interval` (15) |
| escalation | `style.escalation` (`gentle`) | `Escalation` (`Gentle`) | `escalation` (`Steady`) |
| snooze length | `style.snoozeMinutes` (10) | `SnoozeMinutes` (10) | `snoozeMinutes` (10) |
| snooze limit | `style.maxSnoozes` Int? (3; missing = nil) | `MaxSnoozes` int (3) | `snoozeLimit` Int? (null) |
| work minutes | `style.workMinutes` (30) | n/a | `workMinutes` (25) |
| snoozes used | `snoozeCount` | `SnoozeCount` | `snoozes` |
| snoozed until | `snoozedUntil` | `SnoozedUntil` DateTimeOffset | `snoozed` |
| started | `startedAt` | n/a | `started` |
| last alert | n/a (planned notifications) | `LastNotified` DateTimeOffset | `lastAlert` |
| one-off done | `completedAt` Date? | `Finished` bool | `completed` bool |
| last completion | `lastCompletedAt` | n/a | `lastCompleted` |
| archived | `archiveStatus{isArchived, changedAt}` | `Archived` bool (not required) | `archived` bool |
| sync stamp | `createdAt`, `updatedAt` | n/a | `revision` Long |
| Swift only | `proof`, `completionUndo`, `undoneCompletionAt`, `style.{breakThroughFocus, alarmMode, tone}`, `link` URL | | `link` String, `source`, `externalId` also exist |

A shared library would need to read each platform's existing format as-is (three different date encodings, key casings, enum spellings, and weekday numbering), or each platform keeps its own codec and maps to shared types. Either way, no storage migration should be required.

---

## Candidates for sharing

| Rank | Rule | Reason |
| --- | --- | --- |
| Good | Escalation interval math | Pure numeric function, same constants on all three; only the overdue origin needs a decision. |
| Good | Quiet-hours `contains` / next-allowed | Small, pure, minute-based in Swift and Kotlin; C# would only gain precision. |
| Good | Status / grouping | Kotlin already mirrors Swift; removes the two app-level Swift copies. |
| Good | Snooze eligibility and effect | Small; needs one agreed policy on defaults, unlimited and re-snooze. |
| Good | Next-occurrence calculation | Highest value and most divergent; needs an agreed time model (fixed anchor vs moving start) and DST tests first. |
| Maybe | Request validation ranges | Simple, but ranges currently differ and each UI surfaces errors differently. |
| Maybe | `TaskMerge` / quiet-hours merge | Pure, but only Swift syncs today; worth sharing only if Android or Windows gains sync. |
| Maybe | Lock schedule window and `UnlockEvaluator` | Pure logic, but only Swift uses it and requirements depend on platform sensors (steps, NFC). |
| Maybe | Nag message tiers and copy | Pure, but wording and localization are product decisions. |
| Keep native | Storage codecs and `SharedStore` | Formats differ and must stay readable without migration. |
| Keep native | `NagPlanner` notification planning | Shaped by iOS limits (64 pending, repeating triggers, DeviceActivity wakes). |
| Keep native | `AppLock.kt`, Windows lock enforcement | OS adapters (DevicePolicyManager, process killing), not rules. |

C# has no .NET target in KMP. The spike calls a Kotlin/Native DLL through a C ABI instead; see `docs/adr/0001-shared-core-logic.md`.

---

## Divergences to file as separate issues

Document only; none are fixed here.

1. Weekday numbering: Swift `NagTime.weekdays` Sunday = 1 (`Models.swift:48`, `TaskRules.swift:85`) vs Kotlin `Slot.days` Monday = 1 (`Nag.kt:16, 52-54`).
2. Escalation origin: Swift `startAt` (`NagPlanner.swift:189, 353`) vs C# wall-clock `Due` (`Models.cs:38`) vs Kotlin `nagStart` after snooze/work (`Nag.kt:134-137`).
3. Default style: escalation `gentle`/`Gentle` (Swift, C#) vs `Steady` (Kotlin); snooze limit 3 vs unlimited; work minutes 30 vs 25 (`Models.swift:101-108`, `Models.cs:18-20`, `Nag.kt:88-92`).
4. Swift decodes a missing `maxSnoozes` as unlimited while new styles default to 3 (`Models.swift:105, 131`).
5. Re-snooze while snoozed: allowed in Swift/Kotlin (`TaskRules.swift:232-234`, `Nag.kt:106`), forbidden in C# (`Models.cs:57`).
6. Early completion of repeating nags throws in C# (`Models.cs:72`), allowed in Swift/Kotlin (`TaskRules.swift:224-226`, `Nag.kt:108-112`).
7. Swift DST drift: a 02:30 occurrence on a spring-forward day becomes 03:00 and later occurrences keep 03:00, because time of day is re-read from the moved `startAt` (`TaskRules.swift:22-23, 28, 44-45`). Shown by `recurrence.json`, "the day after a skipped time returns to the scheduled time".
8. Inferred C# fall-back flap: a 01:30 `Due` stops being outstanding for about 30 minutes after the clock falls back (`Models.cs:30, 72`); overdue and the future horizon are also wall-clock based (`Models.cs:33, 38`).
9. Kotlin core has no validation: `intervalDays = 0` divides by zero (`Nag.kt:36`); `interval = 0` yields a 0 ms steady delay (`Nag.kt:139`).
10. Validation ranges differ: every-N-days 1...365 (`NagRequest.swift:200`) vs 1...3650 (`NagEditor.kt:130`); snooze limit >= 0 vs 0...100 (`Models.cs:94`) vs 0...1000 (`NagEditor.kt:137`).
11. "No next occurrence": Swift +24 h (`TaskRules.swift:258-259`) vs Kotlin marks completed (`Nag.kt:117`).
12. Monthly default day: Swift start day (`Models.swift:283, 316-321`) vs Kotlin core 1 (`Nag.kt:23`).
13. C# status has no "done today" for repeating nags (`Models.cs:35`), unlike Swift (`NagListView.swift:296`) and Kotlin (`Nag.kt:156`).
14. Check-ins: Swift uses steady cadence while started (`NagPlanner.swift:190`); Kotlin escalates after the work window (`Nag.kt:134-141`).
15. Resolved for unknown keys: Kotlin `Json` now ignores them (`ignoreUnknownKeys = true` in `NagState`). It still rejects unknown enum values, so a newer payload with a new enum case would fail to load in an older Android build; Swift tolerates unknown keys and enum values.
16. Emergency unlock: 1 h auto-lock pause with monthly quota (Swift, `LockRules.swift:113-116`, `Models.swift:708-711`) vs 5 min with no quota (C#, `MainWindow.cs:248`).
17. Quiet hours granularity: hour (C#, `Models.cs:116-123`) vs minute (Swift, Kotlin).
18. Swift grouping lives in two app files (`NagListView.swift:283`, `MenuBarView.swift:184`) rather than `NagCore`.
19. Swift quiet hours on the fall-back night: from the second pass through the window's last hour, `nextAllowed` defers to the end time on the following day, silencing nags for about 24 hours (`NagPlanner.swift:57-62`). Shown by `quiet-hours.json`, "the second 01:15 when clocks fall back".
20. Kotlin quiet hours on the fall-back night: the second pass through the window's last hour isn't treated as quiet (`Nag.kt:73-76`). Same fixture.
21. A nonexistent spring-forward time resolves to 03:00 in Swift and 03:30 in Kotlin and C#, for both occurrences and quiet-hours ends. Pick one policy.
