# Core conformance fixtures

Language-neutral input and output cases for Nag's core rules. The Swift (`NagCore`), C# (`Nag.Core`) and
Kotlin (`NagAndroid/core`) implementations each run every file here, as does the KMP prototype in
`spikes/kmp-core`. See issue #41.

Swift is the reference: `expect` is what `NagCore` does, except where a `swift` divergence marks a bug
in `NagCore` itself. Those cases expect the intended behaviour. Cases where Swift's daylight saving
behaviour was characterized rather than designed say so in their `note`.

## Format

```json
{
  "rule": "escalation",
  "zone": "America/New_York",
  "cases": [
    {
      "name": "gentle tightens after an hour",
      "input": {},
      "expect": {},
      "skip": { "csharp": "why this implementation can't express the case" },
      "divergence": { "kotlin": { "fields": ["startAt"], "reason": "how and why this implementation differs" } }
    }
  ]
}
```

- Times are ISO 8601 instants with an offset. Compare them as instants.
- `zone` is the IANA time zone for wall-clock rules. Files without one don't depend on a zone.
- Implementation keys are `swift`, `csharp`, `kotlin` and `kmp`.
- `skip`: the implementation has no way to represent the input. The runner reports it and moves on.
- `divergence`: a known behaviour difference, recorded rather than fixed. Each entry names the `fields`
  that differ and a `reason`. The runner still runs the case and reports what it got. The case is KNOWN
  only if the set of mismatched fields equals `fields`. It fails on any other mismatched field, and when
  a declared field now matches, so the entry gets trimmed or removed. An optional `actual` pins observed
  values, and may include runner-reported keys that aren't in `expect`, such as `threw`.
- Every `expect` key must be produced. Swift treats a missing key as a mismatch (`<key>: not produced`).
  The C# and Kotlin runners each declare, per rule, the fields they can't compute (C# has no
  `nextTighteningSeconds` or `nextAllowed`, for example). A missing key outside that set is a mismatch,
  so a typo in `expect` fails instead of being skipped.
- Any other mismatch fails the runner's test suite.

## Runners

| Implementation | Runner | Command |
| --- | --- | --- |
| Swift | `Packages/NagKit/Tests/NagCoreTests/ConformanceTests.swift` | `swift test --package-path Packages/NagKit --filter Conformance` |
| C# | `NagWindows/Nag.Core.Tests/Conformance.cs` | macOS/Linux: `TZ=America/New_York dotnet run --project NagWindows/Nag.Core.Tests` (Windows: see below) |
| Kotlin | `NagAndroid/core/src/jvmTest/.../ConformanceTest.kt` | `./gradlew :core:jvmTest` in `NagAndroid` |
| KMP prototype | `spikes/kmp-core` | see `spikes/kmp-core/README.md` |

C# reads wall-clock times in the process's local zone. Its runner skips zoned files unless the local zone
matches `zone`, and says so. Setting `NAG_REQUIRE_CONFORMANCE=1` turns those skips into failures, as CI does.

macOS/Linux:

```sh
TZ=America/New_York NAG_REQUIRE_CONFORMANCE=1 dotnet run --project NagWindows/Nag.Core.Tests
```

.NET on Windows ignores `TZ`, so set the system zone instead (PowerShell):

```powershell
tzutil /s "Eastern Standard Time"
$env:NAG_REQUIRE_CONFORMANCE = '1'
dotnet run --project NagWindows/Nag.Core.Tests
```

Restore your zone afterwards; `tzutil /g` shows the current one, so note it before changing it.
