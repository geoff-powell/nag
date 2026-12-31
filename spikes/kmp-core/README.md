# KMP core prototype (issue #41)

A disposable Kotlin Multiplatform prototype of two rules, escalation intervals and snooze eligibility,
called from Swift and C#. It exists to answer [issue #41](https://github.com/geoff-powell/nag/issues/41);
see [the decision record](../../docs/adr/0001-shared-core-logic.md). No app uses it. Delete this directory
if the decision doesn't need it any more.

The rules are ported from Swift's `NagCore`, which the shared fixtures treat as the reference.

| Piece | Path |
| --- | --- |
| Rules | `src/commonMain/kotlin/com/greenmiststudios/nag/rules/` |
| C ABI for P/Invoke | `src/nativeMain/kotlin/com/greenmiststudios/nag/rules/capi/CApi.kt` |
| Fixture runner (JVM) | `src/jvmTest/kotlin/com/greenmiststudios/nag/rules/ConformanceTest.kt` |
| Swift consumer | `consumers/swift` |
| C# consumer | `consumers/csharp` |

## Bridges

- **Swift:** `NagRules.xcframework` (iOS device, iOS simulator, macOS arm64) through the Objective-C export.
  Kotlin `object`s become `.shared` singletons, nullable numbers become `KotlinInt?`/`KotlinDouble?`, and
  `@Throws(IllegalArgumentException::class)` becomes a Swift `throws`. Any other Kotlin exception would
  crash the app.
- **C#:** `nagrules.dll` (mingwX64) or `libnagrules.dylib` (macosArm64) with flat `@CName` functions.
  Only numbers and UTF-8 strings cross. Functions return a status code (`0` ok, `1` not allowed, `2`
  invalid argument, `3` internal error) and write results through out pointers. `nag_snooze_json`
  returns a string the library allocates; the caller frees it with `nag_free`. Kotlin's default C export
  of classes (stable-reference handles in a struct of function pointers, see the generated
  `*_api.h`) is not used.

## Run

Needs JDK 21. The first build downloads the Kotlin/Native toolchain.

```sh
./gradlew jvmTest assembleNagRulesReleaseXCFramework linkReleaseSharedMacosArm64 linkReleaseSharedMingwX64

# Swift (macOS 15+; run with Xcode 27.1)
./consumers/swift/run.sh

# C# (.NET 10). On Windows, build linkReleaseSharedMingwX64 first; on macOS, linkReleaseSharedMacosArm64.
dotnet run --project consumers/csharp -c Release
```

The `kmp-spike` job in `.github/workflows/windows.yml` builds the DLL and runs the C# consumer on Windows.

Each consumer runs the escalation and snooze cases from `fixtures/core-conformance` through its bridge,
then checks error handling, calls from 16 threads and one rough timing.
