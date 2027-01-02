# ADR 0001: Sharing core rules across the Apple, Android and Windows clients

- Status: proposed
- Date: 2026-12-23
- Issue: [#41](https://github.com/geoff-powell/nag/issues/41)

## Context

Nag's domain rules exist three times:

- Swift `NagCore` (iPhone, Mac, and their extensions)
- C# `Nag.Core` (Windows)
- Kotlin `NagAndroid/core` (Android; already Kotlin Multiplatform `commonMain`, JVM target only). It
  has since moved to `shared/core`; see [ADR 0002](0002-shared-kotlin-core.md).

Issue #85 proposes a Kotlin sync server and #58 a Linux client, so more consumers are coming.

The spike:

- listed the rules and how each copy behaves in [`docs/kmp/rule-inventory.md`](../kmp/rule-inventory.md)
- wrote language-neutral fixtures in [`fixtures/core-conformance`](../../fixtures/core-conformance)
- ran those fixtures in all three test suites
- built a KMP prototype of escalation and snooze rules in `spikes/kmp-core` (removed by
  [ADR 0002](0002-shared-kotlin-core.md); see commit `404369f` for its code)
- called the prototype from a Swift program and a C# program and ran the same fixtures through both bridges

## What the spike found

**The copies have drifted, and not only where expected.** The inventory lists 21 differences. The 51
fixture cases (escalation, snooze, quiet hours, recurrence) confirmed several and found new ones:

- Swift: a daily 02:30 nag hit by spring forward moves to 03:00 and stays at 03:00 from then on.
- Swift: on the fall-back night, quiet hours ending at 01:30 stay quiet until 01:30 the next day.
- Kotlin: on the fall-back night, the second pass through the last hour of quiet hours isn't treated as quiet.
- A nonexistent spring-forward time becomes 03:00 in Swift and 03:30 in Kotlin and C#.
- C# can't snooze again while snoozed, can't complete a repeating nag early, has no unlimited snooze
  limit and works in whole hours for quiet hours.
- Kotlin's steady escalation has no one-minute floor.

Most differences are policy differences (defaults, limits, when overdue starts, which DST rule applies),
not translation mistakes. Sharing code fixes those only once someone decides the policy. Shared fixtures
catch them whether or not the code is shared.

**The bridges work.** The same 26 escalation and snooze cases pass in the prototype on the JVM, from
Swift through the XCFramework, and from C# through P/Invoke. Errors, string ownership and calls from many
threads behave as designed, on macOS and, for C#, on Windows x64 in CI. iOS devices and the real apps
are untested; see the matrix.

## Platform and interop matrix

Verified means built and run in this spike, on an Apple M5 Pro with macOS 27.2, Kotlin 2.4.21,
Gradle 9.9.2, Xcode 27.1 / Swift 6.4 and .NET SDK 10.0.405.

| Path | Status | Evidence or reason |
| --- | --- | --- |
| Kotlin core on the JVM (Android) | Verified | Existing `:core:jvmTest`, plus the new fixture runner. |
| macOS arm64 framework called from Swift (SwiftPM, release build) | Verified | `consumers/swift`: 26 fixture cases, a `@Throws` error caught in Swift, 320,000 calls from 16 threads. |
| iOS arm64 and iOS simulator arm64 frameworks | Built, not run | Slices are in the XCFramework. Nothing ran on a simulator or device. |
| Framework linked into `Nag.xcodeproj` (app plus widget, intents, shield, monitor and Focus extensions) | Untested | Eight targets (two apps and six extensions) import `NagCore` or `NagKit`. Each would load the Kotlin runtime and garbage collector. The DeviceActivity monitor extension runs under a tight memory limit, so this needs measuring on a device. |
| Kotlin exceptions crossing into Swift | Partly verified | `@Throws(IllegalArgumentException::class)` becomes a Swift error (verified). Undeclared exceptions abort, per Kotlin/Native docs; not exercised. |
| Swift export (Swift API without Objective-C) | Not evaluated | The prototype uses the Objective-C export, which produces `KotlinInt?`, `.shared` singletons and `KotlinDouble?` boxes. |
| macOS x86_64 | Not built | Only arm64 slices were built. |
| mingwX64 DLL cross-compiled on macOS | Verified build | `nagrules.dll` is a PE32+ x86-64 DLL that exports the seven `nag_*` functions and imports only `KERNEL32.dll` and `msvcrt.dll` (`llvm-objdump -p`). |
| mingwX64 DLL called from C# on Windows | Verified in CI | The `kmp-spike` job in `windows.yml` (PR #88) built the DLL on Windows Server 2025 and ran the C# consumer on Windows 10.0.26100 x64 with .NET 10.0.16: 26 fixture cases, error codes, JSON strings and 16 threads all passed. |
| macOS arm64 dylib called from C# (.NET 10 `LibraryImport`) | Verified | `consumers/csharp`: 26 fixture cases, status codes for invalid arguments, JSON strings freed by the library, non-ASCII text, 320,000 calls from 16 threads. The same C ABI code is used for Windows. |
| Windows arm64 | Unsupported | Kotlin/Native 2.4.21 has no Windows arm64 target: its `konan.properties` lists only `mingw_x64`. An arm64 .NET process can't load an x64 DLL, and `build.ps1` supports `-Runtime win-arm64`. |
| Direct C# binding to Kotlin classes | Unsupported | There is no Kotlin .NET target. Kotlin/Native's C export of classes gives stable-reference handles in a struct of function pointers that the caller must dispose of. The spike exports a flat `@CName` API instead. |
| Hosting the JVM from .NET | Not evaluated | It would mean shipping a JVM inside the portable Windows app. |
| Single-file Windows publish with the native DLL | Untested | `build.ps1` publishes a single file with `IncludeNativeLibrariesForSelfExtract`, which should bundle the DLL. |
| Distributing the macOS dylib | Needs work | `otool -L` shows an absolute build-path install name. A shipped library needs an `@rpath` install name and code signing. |

## Measurements

These are one run each, to size the costs, not benchmarks.

| Measure | Result |
| --- | --- |
| Clean build of the prototype: JVM tests, XCFramework (3 slices), macOS dylib, Windows DLL | 70 s, warm Gradle daemon, toolchain already downloaded |
| Rebuild after a one-line change | 71 s. Release linking of the five native binaries dominates, so incremental builds save little. |
| Framework binary per Apple slice | 2.5 MB (2,538,936 B for iOS arm64). The XCFramework is 17 MB with dSYMs. Includes the Kotlin runtime and kotlinx-serialization-json. |
| `libnagrules.dylib` / `nagrules.dll` | 2.3 MB / 2.3 MB |
| Escalation interval from Swift | 73 ns per call through the framework, against 3 ns for `NagCore` (probably inlined) |
| Snooze from Swift | 127 ns per call through the framework, allocating a Kotlin object |
| Escalation interval from C# | 34 ns per call through P/Invoke, against 60 ns for managed `Nag.Core` (`NotificationInterval` also does date arithmetic) |
| Snooze from C# as JSON | 1.8 µs per call through P/Invoke, including parsing, allocation and freeing |

Call cost doesn't matter for Nag: rules run a few times per planning pass. Binary size, the runtime in
memory-limited extensions and build time do matter.

## Time zones, daylight saving and clocks

These rules apply whether or not code is shared. The fixtures characterize current Swift behavior, record departures from these rules as
divergences, and will move to rule 3 once the product decision is made.

1. **Pass the clock and zone in.** Rules take `now` and a zone or calendar as parameters and never read
   the system clock or zone. Swift and Kotlin already do this. C# reads `TimeZoneInfo.Local` implicitly,
   which is why its zoned fixtures need the process zone set.
2. **Store instants for events and wall-clock times for schedules.** Snooze ends, alerts and completions
   are instants. A schedule keeps its anchor's local time of day and weekday separately from the
   current occurrence's instant. Swift deriving the time of day from the moving `startAt` is what
   causes its 02:30 to 03:00 drift.
3. **Resolve gaps and overlaps with a single Nag policy (proposed, pending product decision).** A nonexistent
   local time uses the offset from before the gap, so 02:30 becomes 03:30. A repeated local time uses the
   first occurrence. This matches RFC 5545 §3.3.5 for single DATE-TIME values, but differs from §3.3.10,
   which drops recurrence instances at nonexistent local times. It also matches
   kotlinx-datetime; C# matches it for the gap but takes the second 01:30. Swift's current 03:00 would change, which needs a
   product decision.
4. **End a quiet-hours window at the first moment at or after `at` whose local time is the end time.**
   This fixes both fall-back bugs. An end time that falls in a spring-forward gap is resolved with rule 3,
   not pushed to the next day (consistent with the spring-forward quiet-hours fixture; see
   `docs/kmp/rule-inventory.md:134,288`).
5. **Step through days by local date, not by adding 86,400 s.**
6. **Pin zones and dates in tests.** Fixtures name an IANA zone and use 2026 dates. Each platform uses
   its own time zone database (Foundation on Apple, .NET's zone data on Windows, kotlinx-datetime on
   Kotlin), so a database difference shows up as a fixture failure rather than a silent bug.

## Persisted data and boundaries

A shared library must not own storage. Each platform keeps its stored model and format:

- Swift: `Date` as seconds since 2001, `UUID`
- C#: local `DateTime` and `DateTimeOffset` as ISO 8601 strings
- Kotlin: epoch milliseconds

Each maps its model to small boundary types like the prototype's `SnoozeState` and back. Boundary
types use epoch milliseconds, IANA zone IDs and plain numbers, and contain only the fields the rule
reads, so adopting a rule needs no storage migration.

The JSON form of a boundary type ignores unknown keys, so older readers accept newer writers. Kotlin's
current `NagState` codec ignores unknown keys but fails on unknown enum values. C#'s local `Due` is ambiguous during the fall-back hour.
Mapping it to an instant needs the zone, and adds one conversion that can lose information.

## Decision

**Keep native cores and make the shared conformance fixtures the parity mechanism. Defer adopting KMP
for Apple and Windows.**

- The fixtures and the Swift, C# and Kotlin runners in this branch are kept. They run in the existing
  Tests, Windows and Android workflows.
- Differences are fixed natively, one issue each, after their policy is agreed. When a fix lands, its
  `divergence` entry is removed, and the runner fails if the entry is left behind.
- Kotlin code is shared where it costs nothing: Android and a future Kotlin server (#85) use the same
  `core` module.
- `spikes/kmp-core` stayed only as evidence for this record. [ADR 0002](0002-shared-kotlin-core.md) deleted it.

Reasons:

- The rules are small. The escalation rule is about 20 lines in each language. Most of the drift is
  undecided policy, which shared code doesn't settle and shared fixtures expose.
- KMP for Apple would add a second runtime and garbage collector to eight app and extension targets,
  about 2.5 MB per slice, a JDK and Gradle step in the Xcode build (about 70 s for release links) and an
  Objective-C-shaped API. Its effect on the monitor extension's memory is unknown.
- KMP for Windows would replace managed code with a hand-written C ABI, status codes and manual string
  freeing, and would drop Windows arm64, which the build script supports today.

## When to revisit

Revisit if any of these happen:

- A fourth client (#58 Linux) needs the rules.
- Recurrence grows beyond today's seven repeat kinds.
- Kotlin becomes the source of truth for sync (#85).
- Kotlin/Native gains a Windows arm64 target.
- The fixtures show the native copies drifting again after the divergences are fixed.

## Phased plan if KMP is adopted later

1. **Specify (done here).** The fixtures are the specification. The authoritative model is the behaviour
   they encode, which is Swift's `NagCore` except where a `swift` divergence marks a Swift bug.
2. **Converge natively.** Agree each policy, fix the divergences and get all three runners to zero
   known differences. This step pays off on its own.
3. **Harden the Kotlin core.** Move rules into pure functions over boundary types, add validation (the
   core has none today) and keep its JVM runner green. Android and the server use it.
4. **Apple, behind a facade.** Hide each adopted rule behind a `NagCore` Swift protocol with both
   implementations. Run the fixtures against both. Choose the implementation with a build flag. Start
   with the main app, then measure memory in the monitor and shield extensions on a device before
   adding them.
5. **Windows, if still wanted.** Wrap the C ABI in a small C# class that keeps `Nag.Core`'s API.
   Build x64 only, or keep the managed copy for arm64.

**Rollback:** storage is never touched, so rolling back means switching the facade or the dependency
back to the native implementation. No data migrates. The fixtures stay as the safety net in both
directions.
