# Nag

Reminders that don't give up, plus app locks like [Brick](https://getbrick.app). Built for ADHD brains
that forget things the moment they leave the screen.

A standalone native [Windows client](NagWindows/README.md) is available in `NagWindows`: local nags,
recurring reminders, tray notifications and voluntary app locks. Its storage is independent of the
Apple apps; iCloud sync is not available on Windows.

The [Android client](NagAndroid/README.md) offers local nags, recurring reminders, notification
actions, and a home screen widget. Its rules live in the Kotlin Multiplatform module in
[`shared/`](shared/README.md), which the placeholder Kotlin server in [`server/`](server/README.md) also
builds against.

- **Nags** keep reminding you until something is actually done. They come more often the longer it
  waits, snoozes are limited, and the wording gets pushier. Nags can need a physical key scanned to
  finish (an NFC sticker on the pill bottle, say).
- **Locks** block the apps you choose until you've earned them back: finish specific nags, clear
  everything that's due, scan a key, walk some steps, wait out a timer, or type out a commitment.
  Locks switch on by hand, on a schedule, or automatically whenever a nag is due.
- **iPhone and Mac.** The iPhone uses Screen Time to block apps. The Mac app lives in the menu bar,
  hides or quits blocked apps, and keeps a reminder panel on screen while anything is due. Nags sync
  between them through iCloud.
- **Live Activities.** On iPhone, an overdue nag and an active lock can appear on the Lock Screen and
  Dynamic Island. Enable Live Activity in Nag's Settings if it is off, and allow Live Activities in
  iPhone Settings. Open Nag to start or refresh them: activities cannot start while the app is closed,
  and they end after eight hours.

## Android screenshots

<p>
  <img src="NagAndroid/screenshots/nag-list.png" alt="Android nag list showing Now, Coming up, and Done" width="240">
  <img src="NagAndroid/screenshots/nag-detail.png" alt="Android nag details with Done, Snooze, and Start actions" width="240">
  <img src="NagAndroid/screenshots/nag-editor.png" alt="Android nag editor with date, time, recurrence, and reminder settings" width="240">
</p>

## Setup

1. Open `Config/Signing.xcconfig` and set:
   - `DEVELOPMENT_TEAM` to your Team ID
   - `NAG_BUNDLE_ID` to something unique, e.g. `com.yourname.nag`
2. Open `Nag.xcodeproj`. Signing is automatic. Xcode registers the app group
   (`group.<NAG_BUNDLE_ID>`), the iCloud key-value store, push notifications and the CloudKit
   container (`iCloud.<NAG_BUNDLE_ID>`, used for accountability buddies) for you. If the container
   isn't created automatically, add it under the iPhone app's Signing & Capabilities → iCloud.
   Before shipping a build that uses buddies, deploy the CloudKit schema to production in the
   [CloudKit Console](https://icloud.developer.apple.com).
3. Run the **Nag** scheme on an iPhone, and **NagMac** on your Mac.

You need a **paid Apple Developer account**. Family Controls (Screen Time), app groups, Time Sensitive
notifications, NFC and iCloud all need one. The Family Controls entitlement works for development
builds without approval. Shipping through TestFlight needs Apple's approval first; see
[Releasing](#releasing).

### Simulator vs device

Screen Time (choosing apps, shields, DeviceActivity) and NFC only work on a **real iPhone**. Nags,
editing, notifications and the unlock flow work in the simulator, which is fine for UI work.

### Tests

```sh
cd Packages/NagKit && swift test
```

The scheduling, escalation, quiet hours, unlock and sync rules all live in `NagCore` and are covered
there, and the MCP server in `NagMCP` is tested down to a real HTTP round trip. The Tests workflow runs them and builds both apps on every push to `main`.

`NagUITests` drives the iPhone app end to end in the simulator: creating, editing, completing,
snoozing, reopening, duplicating and deleting nags. The app launches with a seeded throwaway store
(see `Nag/App/UITesting.swift`), so the tests never touch your real nags or iCloud.

```sh
xcodebuild test -scheme Nag -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

To review animations, `scripts/record-ui.sh` records each UI test as an MP4 (60 fps, for frame-by-frame
review) and a GIF in `build/ui-recordings`. Pass test names to record only those.

`NagMacUITests` drives the Mac menu bar app the same way, with its own seeded store (see
`NagMac/MacUITesting.swift`): the menu bar extra, quick add, the main window, each section and the
nag editor. After each step it leaves Nag idle for a few seconds and fails if Nag is using more than
half a core or 500 MB, or if its main thread has stopped responding. That catches update loops like
the one that once hung Nag at launch.

```sh
xcodebuild test -scheme NagMac -destination 'platform=macOS' -only-testing:NagMacUITests
```

The first run asks for Accessibility access for the test runner.

#### Snapshot tests

`NagSnapshotTests` (iPhone) and `NagMacSnapshotTests` (Mac) render the apps' SwiftUI screens with
[swift-snapshot-testing](https://github.com/pointfreeco/swift-snapshot-testing) and compare them with
PNG goldens committed next to the tests in `__Snapshots__`. Android has its own Paparazzi suite; see
[Screenshot tests](NagAndroid/README.md#screenshot-tests).

- **iPhone:** the nag list (every section, and empty), the nag editor, the Lists tab (full and empty),
  a list and the list editor, the locks list, the unlock flow and settings. Each is rendered in light, in
  dark, and in light at the first accessibility text size, on an iPhone 18 Pro screen. Nag only runs on
  iPhone, so there are no iPad goldens.
- **Mac:** the Nags, Lists, Locks and Settings sections of the main window, a list, the nag and list
  editors and the menu bar extra, in light and dark. The sections are drawn without the sidebar, because
  AppKit draws its vibrant labels outside what a view snapshot can capture.

The fixtures are the UI tests' seeds plus a few nags, lists and locks. Time is pinned to 09:30 UTC on
Tuesday 10 March 2026 through the `fixedNow` environment value. The test schemes set the UTC time zone and
the en_US locale, animations are off, and the models stay off iCloud, notifications, Screen Time and
launch at login.

Liquid Glass adds noise that changes from frame to frame, so the iPhone goldens are rendered with Reduce
Transparency on, which draws the glass opaque. The script turns it on in the simulator. iPhone renders are
compared pixel by pixel: a pixel counts as different when a channel is off by more than 8 out of 255, and
up to 100 may differ, which a one-character text change already exceeds.

```sh
scripts/snapshot-tests.sh            # compare both apps with the goldens (ios or mac for one)
scripts/snapshot-tests.sh --record   # re-record after an intentional visual change
```

The script creates an iPhone 18 Pro simulator on iOS 27.2 if needed. Install the general iOS 27.2
runtime (build 24B8117) with `xcodebuild -downloadPlatform iOS -buildVersion 24B8117`: asking for 27.2
gets the iPhone Duo runtime instead. Goldens depend on the Xcode, simulator and macOS versions, so record
with Xcode 27.2, which the Tests workflow uses. Recording rewrites every golden. Check the changed PNGs
with `git diff` before committing them, and delete the PNGs of renamed or removed tests. To record one test, run `xcodebuild
test` with `-only-testing:` and `TEST_RUNNER_SNAPSHOT_TESTING_RECORD=all`.

When a snapshot differs, the script copies its reference, failure and difference images to
`build/snapshots/ios-failures` or `build/snapshots/mac-failures`. The Tests workflow runs the script on
GitHub's `xcode-27` runner and uploads those images and the result bundles as the `snapshot-failures`
artifact. The committed goldens were recorded with Xcode 27.3, and the Mac ones on macOS 27.2; that runner
has Xcode 27.2 and macOS 27.0. If a check fails there only because of those versions, use the artifact's
failure images as the goldens.

## Releasing

### iPhone: TestFlight

One-time setup:

1. In [App Store Connect](https://appstoreconnect.apple.com), go to **Apps → + → New App**. Choose
   iOS, pick the bundle ID `com.greenmiststudios.nag`, and give it a name that isn't taken
   (the name can differ from "Nag" on the home screen).
2. [Request Family Controls distribution](https://developer.apple.com/contact/request/family-controls-distribution)
   for all four bundle IDs: the app plus `.monitor`, `.shield-config` and `.shield-action`.
   Apple reviews this by hand and can take a few weeks. **Uploads fail until it's approved.**

Then, for each build:

```sh
scripts/testflight.sh            # archive and upload
scripts/testflight.sh --dry-run  # archive and export locally, no upload
```

Every run gets a new build number automatically. After processing, add testers in App Store
Connect → TestFlight.

### Mac: notarized download

TestFlight for Mac only accepts sandboxed apps, and a sandboxed app can't hide or quit other apps.
So the Mac app ships as a Developer ID–signed, notarized zip attached to a GitHub release.

One-time setup, on the Mac you release from (it must have run NagMac from Xcode once, which
registers it):

```sh
xcrun notarytool store-credentials nag-notary --apple-id YOU@EXAMPLE.COM --team-id EY47F36LGH
```

It asks for an app-specific password, which you create at
[account.apple.com](https://account.apple.com) → Sign-In and Security → App-Specific Passwords.

Then:

```sh
scripts/release-mac.sh            # archive, notarize, staple, create a GitHub release
scripts/release-mac.sh --dry-run  # archive and export only
```

Set `NAG_GITHUB_USER=geoff-powell` if more than one GitHub account is signed in to `gh`.

### Deploying from GitHub Actions

Three workflows:

- **Tests** (`.github/workflows/tests.yml`) runs the unit tests and the Mac UI tests, and builds both apps, on every push to
  `main` and every pull request.
- **Deploy** (`.github/workflows/deploy.yml`) uploads the iPhone app to TestFlight, notarizes the
  Mac app, and builds the Android debug APK. It publishes one GitHub release tagged
  `v<version>-<build>` with the available Mac zip and Android APK. All three apps use the same
  version and build number. CI computes it as `4000000 + (100 * run number) + attempt`, so
  new Deploy runs get higher numbers and reruns have their own number. Release notes link to
  the Actions run. If you release an Apple build locally after a CI deploy, set
  `NAG_BUILD_NUMBER` explicitly to a higher value before uploading.
  Deploy runs on `main` once Tests passes for that commit, or when you
  push a tag like `v1.0`. From **Actions > Deploy > Run workflow**, you can also choose all
  platforms, both Apple apps, or a single platform. Android runs its own tests and lint before
  packaging. Its debug APK is for sideloading and may require uninstalling an earlier build if
  the signing key differs.
- **Bump version** (`.github/workflows/bump-version.yml`) changes the app version
  (`MARKETING_VERSION` in `Config/Base.xcconfig`) on a `bump-version/<version>` branch and opens a
  pull request for it. Start it from **Actions → Bump version → Run workflow** and pick patch, minor
  or major, or "set" with an exact version. Merging the pull request ships the new version. Pull
  requests opened by a workflow don't start Tests by themselves, so the workflow starts Tests on the
  branch and the result shows on the pull request. It needs **Settings → Actions → General → Allow
  GitHub Actions to create and approve pull requests** turned on. To bump locally instead, run
  `scripts/bump-version.sh minor` (or `patch`, `major`, `1.4.2`) and commit the change.

The Apple deploy jobs need these repository secrets for signing and distribution. Set them once with `gh`
from this folder, signed in as the repo owner (`gh auth switch --user geoff-powell`).

| Secret | What it is |
| --- | --- |
| `ASC_KEY_ID` | App Store Connect API key ID |
| `ASC_ISSUER_ID` | App Store Connect issuer ID |
| `ASC_KEY_P8_BASE64` | The API key's `.p8` file, base64 encoded |
| `SIGNING_CERTS_P12_BASE64` | Your Apple Development and Developer ID Application certificates in one `.p12`, base64 encoded |
| `SIGNING_CERTS_P12_PASSWORD` | The password you gave that `.p12` |
| `MAC_PROFILE_BASE64` | Developer ID provisioning profile for the Mac app, base64 encoded (Mac deploys only) |

**1. API key.** In [App Store Connect](https://appstoreconnect.apple.com) go to **Users and Access →
Integrations → App Store Connect API → Team Keys → +**. Give it the **Admin** role, which Xcode needs
to manage signing. Download the `.p8` (you only get one chance), then:

```sh
gh secret set ASC_KEY_ID          # paste the Key ID
gh secret set ASC_ISSUER_ID       # paste the Issuer ID shown above the keys list
base64 -i AuthKey_XXXXXXXXXX.p8 | gh secret set ASC_KEY_P8_BASE64
```

**2. Certificates.** In Xcode, open **Settings → Accounts**, select your team, then **Manage
Certificates → + → Developer ID Application**. In **Keychain Access → My Certificates**, select both
*Apple Development: …* and *Developer ID Application: …*, then **File → Export Items** as a `.p12`
with a password:

```sh
base64 -i Certificates.p12 | gh secret set SIGNING_CERTS_P12_BASE64
gh secret set SIGNING_CERTS_P12_PASSWORD
```

Delete the `.p12` afterwards; it contains your private keys.

**3. Mac provisioning profile.** At [developer.apple.com](https://developer.apple.com/account/resources/profiles/list),
go to **Profiles → +** and choose **Developer ID** (macOS). Pick the App ID
`com.greenmiststudios.nag.mac` and your Developer ID certificate, and name it something like
*Nag Mac Developer ID*. Download it, then:

```sh
base64 -i Nag_Mac_Developer_ID.provisionprofile | gh secret set MAC_PROFILE_BASE64
```

If the App ID isn't listed, run the NagMac scheme from Xcode once on your Mac, which registers it.
The profile expires after a few years. Make a new one and update the secret when it does.

Deploy checks for missing secrets first, on a cheap Linux runner. A platform whose secrets are
missing is skipped and the run fails with their names, but the other platform still ships and gets
its release. iPhone deploys also need the Family Controls distribution approval described above.
Mac deploys don't.

#### Google Play

The Android job also uploads a signed app bundle to the Play Console **internal testing**
track for package `com.greenmiststudios.nag`, using the same build number. It needs these secrets:

| Secret | What it is |
| --- | --- |
| `PLAY_SERVICE_ACCOUNT_JSON` | JSON key for a Google Cloud service account with release access in Play Console |
| `ANDROID_UPLOAD_KEYSTORE_BASE64` | The upload keystore (`.jks`), base64 encoded |
| `ANDROID_UPLOAD_KEYSTORE_PASSWORD` | The keystore's password |
| `ANDROID_UPLOAD_KEY_ALIAS` | The upload key's alias |
| `ANDROID_UPLOAD_KEY_PASSWORD` | The upload key's password |

**1. Upload key.** Create it once and keep a backup outside the repo:

```sh
keytool -genkeypair -v -keystore nag-upload.jks -alias upload -keyalg RSA -keysize 4096 -validity 10000
base64 -i nag-upload.jks | gh secret set ANDROID_UPLOAD_KEYSTORE_BASE64
gh secret set ANDROID_UPLOAD_KEYSTORE_PASSWORD
gh secret set ANDROID_UPLOAD_KEY_ALIAS     # upload
gh secret set ANDROID_UPLOAD_KEY_PASSWORD
```

**2. First upload by hand.** The Play API can't create an app, so in
[Play Console](https://play.google.com/console) choose **Create app**, then set up **Internal
testing** with a tester list. Build a signed bundle locally, upload it to that track, accept Play
App Signing, and roll out the release. Until the app's first release is rolled out, Play rejects
completed releases from the API. If Deploy needs to run before then, set the repository variable
`PLAY_RELEASE_STATUS` to `draft` (`gh variable set PLAY_RELEASE_STATUS --body draft`) and delete
it afterwards.

```sh
cd NagAndroid
NAG_UPLOAD_KEYSTORE=../nag-upload.jks NAG_UPLOAD_KEYSTORE_PASSWORD=… NAG_UPLOAD_KEY_ALIAS=upload \
  NAG_UPLOAD_KEY_PASSWORD=… NAG_BUILD_NUMBER=1 ./gradlew :app:bundleRelease
# app/build/outputs/bundle/release/app-release.aab
```

**3. Service account.** In [Google Cloud](https://console.cloud.google.com/iam-admin/serviceaccounts),
create a service account and a JSON key for it, and enable the Google Play Android Developer API. In
Play Console, go to **Users and permissions → Invite new users**, add the service account's email,
and grant **Release to testing tracks** for Nag. Then:

```sh
gh secret set PLAY_SERVICE_ACCOUNT_JSON < service-account.json
```

Without these secrets, Android still builds the debug APK for the GitHub release and the run reports
which Play secrets are missing.

#### Automatic updates (Mac and Windows)

The Mac and Windows apps check for a newer version about every six hours and download it in the
background. They don't install it unannounced: Nag says an update is ready, and you restart when it
suits you. If you don't, it installs the next time Nag quits (Mac) or starts (Windows). Restarting is
held back on the Mac while a strict lock is on, and Windows asks first during a lock.

Each Deploy refreshes two files on a fixed GitHub release named `updates`, which the apps read, so they
don't depend on which release is the latest:

| File | Read by | Made by |
| --- | --- | --- |
| `appcast.xml` | Mac (Sparkle) | `scripts/make-appcast.sh`, in the Mac job |
| `windows-update.json` | Windows | `NagWindows/write-update-manifest.ps1`, in the Windows job |

- **Mac** uses [Sparkle](https://sparkle-project.org). The appcast carries an EdDSA signature for the
  zip, and Sparkle rejects a download that doesn't verify against the public key (`SUPublicEDKey`) in
  `Config/NagMac-Info.plist`. Notarization still applies. Debug builds never update.
- **Windows** isn't code signed. The manifest carries the zip's SHA-256 and the app checks the
  download against it, only accepts files hosted on this repository's releases, then swaps the files in
  (the running `Nag.exe` is renamed to `Nag.exe.old` and removed next start). Local builds have no
  build number and never update. The checksum catches corrupted or swapped downloads, but it comes
  from the same release as the zip, so it isn't a substitute for code signing.
- Only Deploy publishes feeds. A Mac release made by `scripts/release-mac.sh` on your machine isn't
  offered to installed copies.

The Mac job needs one more secret, the private half of the update signing key:

| Secret | What it is |
| --- | --- |
| `SPARKLE_ED_PRIVATE_KEY` | The text of the Sparkle EdDSA private key |

Without it the Mac build still ships and Deploy warns that installed copies won't be offered it.
The matching public key is already in `Config/NagMac-Info.plist`. To set up or replace the key pair,
download a [Sparkle release](https://github.com/sparkle-project/Sparkle/releases) and run:

```sh
./bin/generate_keys --account nag-updates            # creates the key in your keychain, prints the public key
./bin/generate_keys --account nag-updates -x key.txt # exports the private key
gh secret set SPARKLE_ED_PRIVATE_KEY < key.txt
rm key.txt
```

Keep a backup of the private key somewhere safe. If you lose it, installed copies can't verify updates
signed with a new key, so they would have to be reinstalled by hand. Replacing the public key in
`Config/NagMac-Info.plist` takes a release that is still signed with the old key.

## How it works

```
Packages/NagKit
  NagCore    Plain Swift: models, nag planning, lock rules, unlock requirements,
             shared JSON store, iCloud merge. Fully unit tested.
  NagMCP     MCP server for AI assistants: protocol, tools, stdio and HTTP
             transports. Used by the Mac app. Unit tested.
  NagKit     Apple frameworks: notifications, iCloud sync, and on iOS the
             Screen Time glue (shields, DeviceActivity schedules, NagEngine).
Nag/              iPhone app (SwiftUI)
NagMonitor/       DeviceActivity monitor: wakes Nag in the background
NagShieldConfig/  The screen shown over a blocked app
NagShieldAction/  The buttons on that screen
NagMac/           Mac menu bar app
CreateNag/        Create Nag intents for Siri and Shortcuts, built into both apps
Config/           xcconfigs, Info.plists, entitlements
```

**Staying persistent with Nag closed.** On iPhone, a nag that's due gets a *repeating* notification
that keeps firing even if Nag never runs again. Future nags are planned along their escalation
curve, within iOS's limit of 64 pending notifications. To change the plan when things shift (a nag
starts, escalation steps up, quiet hours begin, a timed unlock ends), Nag registers DeviceActivity
schedules. iOS runs `NagMonitor` at those moments even when Nag isn't open, and the monitor re-syncs
shields and notifications.

**Locks on iPhone.** Each lock has its own named `ManagedSettingsStore`. Scheduled locks and timed
unlocks are DeviceActivity intervals, so they switch on and off with Nag closed. Tapping "Unlock in
Nag" on a shield sends a notification that opens that lock's unlock screen, because shields can't
open apps directly.

**Locks on Mac.** macOS doesn't offer Screen Time shields to third-party apps, so the Mac app enforces
locks itself. It watches app launches and activations, hides blocked apps (or quits them in strict
mode), and shows a lock panel saying what's left to do. A strict lock also stops Nag from quitting
normally. Turn on *Open at login* so locks survive a restart.

**Keys.** NFC tags are identified by their hardware ID, and codes by their contents. Only a SHA-256
hash is stored. Nag can print a fresh QR code for you, or use any barcode you already own.

**Accountability buddy (iPhone).** Off until you turn it on in Settings → Accountability buddy. You
pick nags and locks to share, then invite one person with the system sharing sheet. Nag keeps a small
record for each shared item (title, done / still due / started, due date, last done) in a `Buddy` zone
in your private CloudKit database, shared zone-wide with that person. Nothing else leaves the phone.
Your buddy sees each item as "did it" or "still due" and can send a nudge, at most once per item until
it's done or every four hours. Nudges arrive as quiet notifications and are deleted once read. Stopping
sharing deletes the zone. Which items are shared is a set of IDs on its own iCloud key
(`nag.buddy.shared.v1`) instead of a flag on each nag, because older builds re-encode nags and would drop
an unknown field. The Mac app doesn't share or follow yet.

**Sync.** Nags, quiet hours and the completion history behind the weekly review sync through iCloud
key-value storage. Locks and keys are specific to each device (app selections and NFC tags don't carry
across). Edits merge last-writer-wins, except that a completion is never lost to an older edit from the
other device. Each device publishes its completion history under its own key and merges in the others':
the last 10 weeks completion by completion, older weeks as weekly totals, with undos winning
(`CompletionHistory.merge`).

**Mac takes over at the desk.** While the Mac is in use (unlocked, awake, input in the last 5 minutes),
it writes a heartbeat to iCloud saying it's active for the next 15 minutes, refreshed every 5. The
iPhone plans sparse reminders (at most every 30 minutes) up to that moment and its usual escalation
after it, so it's back to full nagging even if it never hears the Mac go idle. No heartbeat, an
expired one, or a clock that looks wrong all mean full nagging. Either device can switch this off in
Settings. The rules live in NagCore (`DeviceHandoff`, `NagPlanner`).

**Places.** Optional. Save a place (Settings > Places) and a nag can start when you arrive at or leave
it, once or every time, and a lock can switch on while you're there. Places, and whether you're at them,
stay on the device; nags only carry the place's ID and name, so a nag made on the iPhone shows "Home
(another device)" on the Mac until you link it to one of the Mac's places. Monitoring uses `CLMonitor`
for up to 20 places, preferring ones locks and active nags use. iOS relaunches Nag in the background
for an arrival; the Mac only notices while Nag is running. A waiting place nag stores a far-future
start, so builds without place support see it as upcoming and never nag. The trigger itself is kept
in the nag and in a separate iCloud key (`nag.placeTriggers.v1`) that older builds never write, so an
older build saving the nag can't erase it. The arrival and lock rules live in `NagCore` (`Places.swift`).

## Adding nags from other apps

Other apps can hand Nag a nag in two ways. Both record a **source** (shown on the nag) and, optionally,
the source's **ID** for the item. Sending the same source and ID again updates that nag instead of
adding a duplicate, and a finished one-off nag that's been moved (a rescheduled event, say) nags again.

**Siri.** Say "Nag me with Nag", or name a preset: "Add a medication nag in Nag" (also chore,
appointment or someday). Siri asks what to nag you about, then "When should I start nagging?". Answer
with a time ("8 PM", "tomorrow at 9", "in 20 minutes") or say "now". On iOS 27 and macOS 27, Nag also
adopts the system's Create Reminder schema, so Apple Intelligence Siri can fill in the title, start and
repeat from one sentence, such as "Nag me to take my meds at 8 every day". Places ("when I get home")
aren't supported yet.

**Shortcuts.** The *Create Nag* action, on iPhone and Mac, takes a title, notes, start, repeat (including
every N days and a day of the month), interval, preset, source, source ID and link, and adds the nag
straight away. It only asks about the start when Siri had to ask for the title, so automations run
without questions. That's the bridge to most other apps:

- Calendar: a Shortcuts automation that runs *Find Calendar Events*, then *Create Nag* for each, with
  something stable about the event (its title, say) as the source ID.
- Notes, Safari and anything with a share sheet: a shortcut that shows in the share sheet and passes
  the shared text to *Create Nag*.
- AI assistants: Siri and Apple Intelligence can run the action. On the Mac, an assistant that can run
  shell commands can use `shortcuts run "<your Create Nag shortcut>"`.

On iPhone, *Add Task to List* adds a task to a task list, and *Tick Off List Task* ticks off a named task
or the next open one. Ticking a task off counts as starting the list's nag. Siri knows your lists by
name: "Add to my packing list in Nag", "Tick off my chores list in Nag".

**`nag://add` links.** Anything that can open a URL: a link in Notes, a Calendar event's URL field, a
Muse card, a script or an AI assistant. A link opens the editor filled in, so nothing is added until
you tap Save.

```
nag://add?title=Reply+to+Sam&at=2026-10-30T09:00&repeat=weekdays&source=Muse&id=card-42&link=https%3A%2F%2F…
```

| Parameter | Meaning |
|---|---|
| `title` | Required. What to do. |
| `notes` | Extra detail. |
| `at` | When nagging starts: ISO 8601 (`2026-10-30T09:00:00Z`), local (`2026-10-30T09:00`), a date (9 AM) or a time (`17:30`, next time it comes round). |
| `in` | Start after a delay: `30m`, `2h`, `1h30m`, `1d`. Ignored when `at` is set. |
| `repeat` | `once`, `daily`, `weekdays`, `weekly` or `custom`. |
| `times`, `days` | A custom schedule: `times=09:00,21:00&days=mon,wed,fri` (`days` also takes `weekdays`, `weekends`, `daily`). |
| `every` | Minutes between nags. |
| `escalation` | `steady`, `gentle` or `relentless`. |
| `snooze`, `snoozes` | Snooze length in minutes, and how many per occurrence (or `unlimited`). |
| `focus` | `true` or `false`: break through Focus. |
| `source`, `id` | Who sent it, and their ID for the item. |
| `link` | A URL that opens the original item, shown on the nag. |

The parsing and update rules live in NagCore (`NagRequest`, `NagLink`, and `SpokenStart` and
`NagRecurrence` for Siri) and are unit tested. The intents themselves are in `CreateNag/`, which both
apps build.

## Apple Intelligence

On an iPhone or Mac with Apple Intelligence (iOS and macOS 26), turning on *Use Apple Intelligence* in
Settings adds some on-device help. It's off by default, and none of it shows where the model isn't
available.

- **Suggest a first step** in the editor fills the notes with one small action to get going.
- **Break into steps** fills an empty step list with a suggested routine.
- **Quick add** (above the nag list on iPhone, the sparkles button or ⌘Return in the Mac menu bar) reads text
  like "dentist thu 3pm" or "bins every tuesday 7pm" and opens the editor filled in. Nothing is saved
  until you tap Save. If it can't read the text, the editor opens with what you typed as the title.
- **Fresh wording.** Saving a nag writes a few extra notification lines in its tone. From the third nag
  on, every other nag uses one of them, so the built-in lines, which get firmer the longer you wait,
  still come through. The lines stay on the device that wrote them and aren't synced.

Everything runs on device; nothing is sent to a server. The model's output is checked in NagCore
(`AssistantOutput`, `QuickAddFields`) before it reaches a nag: lengths and step counts are capped,
blanks and repeats are dropped, and quick-add dates are worked out by Nag rather than the model.

## AI assistants

### Paste from AI (iPhone)

ChatGPT, Claude and other assistant apps on the iPhone can't reach Nag directly, so Nag reads their
replies instead. Tap the clipboard button above the nag list, then **Copy instructions for your AI** and
paste them into ChatGPT's custom instructions, a Claude project or a custom GPT. After that, ask the
assistant to "nag me about" something, copy its reply, and tap **Paste** in Nag.

Nag reads `nag://add` links and JSON that uses `create_nag`'s argument names (below): one nag, a list,
or `{"nags": [...]}`, bare or in a code block, with any other text around it.

```json
{"nags": [{"title": "Call the dentist", "start": "2026-01-15T09:00", "source": "ChatGPT", "external_id": "dentist"}]}
```

One nag opens in the editor. Several are listed to check, and none are added until you tap **Add**. An
item with the same `source` and `external_id` as an existing nag updates it. The parsing lives in
NagCore (`PastedNags`) and is unit tested.

### MCP

The Mac app is also a [Model Context Protocol](https://modelcontextprotocol.io) server. It offers these
tools:

| Tool | Does |
|---|---|
| `create_nag` | Adds a nag, or updates the one with the same `source` and `external_id`. Takes the same options as `nag://add`. `source` defaults to the client's name. |
| `list_nags` | Lists nags by status: `open` (default), `due`, `upcoming`, `done` or `all`. |
| `complete_nag` | Marks a nag done, by `id` or `external_id`. Nags that need a key scan can only be finished on the iPhone. |
| `snooze_nag` | Snoozes a due nag, if it has snoozes left. |
| `list_lists` | Lists task lists with their tags, progress, tasks and linked nag. Filter by `tag` or one `list`. |
| `create_list` | Adds a task list with optional `tags` (created if new) and `tasks`. |
| `add_list_tasks` | Adds tasks to a list, named by its id or title. |
| `complete_list_task` | Ticks off a task by id or title, or the next open one. `done: false` puts a task back. |

Nags and lists made this way sync to the iPhone like any others.

**Apps on this Mac** (Claude Desktop, Claude Code, Cursor, VS Code) run Nag as a stdio server. Settings >
AI assistants has buttons that copy the config, which looks like this:

```json
{ "mcpServers": { "nag": { "command": "/Applications/Nag.app/Contents/MacOS/Nag", "args": ["--mcp"] } } }
```

`Nag --mcp` works on the same store as the menu bar app and opens it in the background if it isn't
running, since the app is what does the nagging.

**Over HTTP**, for clients on other machines or ones that only speak HTTP, turn on *Serve over HTTP* in
Settings. It serves MCP's Streamable HTTP transport at `http://127.0.0.1:4747/mcp` (the port can be
changed), or on the network when *Allow other devices on the network* is on. Every request needs
`Authorization: Bearer <token>`, using the token from Settings. Requests from web pages are refused.
For Claude Code:

```sh
claude mcp add --scope user --transport http nag http://127.0.0.1:4747/mcp --header "Authorization: Bearer <token>"
```

The server speaks plain HTTP. On a network you don't trust, or to reach it from the internet, put it
behind an HTTPS tunnel.

**Claude and ChatGPT connectors, including on iPhone.** Connectors run in the assistant's cloud, so they
also work in the Claude and ChatGPT iPhone apps, while this Mac is on and Nag is running. Turn on *Serve
over HTTP*, then reach it over HTTPS with a tunnel such as `cloudflared tunnel --url http://localhost:4747`
or Tailscale Funnel. Paste the tunnel's https address into *Public URL* and copy the *Connector URL*
(`https://…/mcp`). In Claude, add it under Settings › Connectors › Add custom connector; in ChatGPT, turn on
developer mode and create a connector with that URL. When the connector signs in, a Nag page opens: enter
the token from Settings as the connection code and choose Allow. After five wrong codes in 15 minutes,
sign-in is refused until the window passes.

Nag implements the OAuth parts of MCP's authorization spec itself (`MCPOAuth`): dynamic client
registration, PKCE (S256), 24-hour access tokens and rotating refresh tokens, stored as SHA-256 hashes in
this Mac's user defaults. Connected apps are listed in Settings, where each can be disconnected. Making a
new token doesn't disconnect them.

## Honest limits

Nag makes avoiding things harder, not impossible. That's deliberate: it's a tool you set up for
yourself.

- iPhone: you can switch off Nag's Screen Time access in Settings, which removes the locks. Strict
  mode stops apps from being deleted, but not that.
- Mac: Force Quit or Activity Monitor can still kill Nag. Open at login brings it back after a
  restart. Blocked apps are hidden rather than covered, and websites aren't blocked on the Mac.
- Emergency unlocks (3 a month by default) are the intended way out. Changing the allowance is
  blocked while a lock is on.
- Repeating notifications fire at a fixed interval. Escalation and quiet-hour changes happen when
  iOS wakes the monitor extension, which is usually on time but not to the second.
- If Screen Time access isn't granted and quiet hours are on, Nag uses one-off notifications only, so
  it never nags at night without a way to stop.
- Walk and key-scan requirements can only be met on the iPhone.
- Place nags and locks need location access, and work with Nag closed only with "Always". They
  resume after the first unlock following a restart, can be a few minutes late, and on the Mac only
  work while Nag is running.
- A nag you delete comes back if its source sends the same item again, for example on the next run
  of a Shortcuts automation.
