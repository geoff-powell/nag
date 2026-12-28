# Android screenshot tests (#57)

## Intent

Catch visual regressions in the production Android Compose UI in PRs, without an emulator, and make failures easy to inspect. Issue #56 is already on `main`; base the implementation on the latest `origin/main`.

## Approaches

- **Paparazzi for Android (approved):** Render the production composables in Android layoutlib and integrate with the existing Android JVM CI. Paparazzi does not render Compose Desktop.
- **Roborazzi for both targets:** One tool could cover Android and Compose Desktop, but Nag does not currently ship a Compose Desktop target. Document Roborazzi as the option to revisit if that target is added, rather than introducing a second renderer now.

## Design

- Render the same Android Compose shell, list and rows, detail/actions, editor, settings, and locks views that ship in the app. Keep storage, permissions, alarms, and navigation side effects outside screenshot fixtures. Preserve production UI and behavior.
- Cover light and dark, 1.0× and 1.5× font scale, a phone and a tablet wide enough to show the two-pane layout, and RTL in the list/detail layouts. Include meaningful populated and empty/example states rather than duplicating the entire configuration matrix for every screen.
- Set fixed fixture IDs, time, time zone, locale, and non-dynamic Material colors. Keep renderer and baseline generation on compatible versions with the existing JDK 21, Gradle wrapper, and Android SDK 36; prefer Linux for recording and verification so they match CI.
- Commit golden PNGs in Git. Run `:app:verifyPaparazziDebug` in the existing Android workflow and upload a readable diff/report when verification fails. Document how to record, verify, inspect, and review goldens.
- Acceptance: the correct baselines pass; a temporary visible change fails verification with a readable diff; reverting that change passes again. No desktop or instrumentation suite is added.
