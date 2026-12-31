# Nag server (placeholder)

A stub JVM app for the Kotlin sync server planned in
[#85](https://github.com/geoff-powell/nag/issues/85). Today it only proves that a non-Android Kotlin
build can use the shared rules in [`shared/`](../shared/README.md): it reads a Nag state file and
prints how many nags are in each group and when the next reminder is due.

Use JDK 21 and an Android SDK (the shared build configures its Android target).

```sh
./gradlew test
./gradlew run --args=/path/to/state.json
```
