# Android app shortcuts, Quick Settings tiles and overdue notification

Issues #15, #16 and #17 shipped on iPhone and Mac. This brings the parts that fit Android to the Android app so
those issues only have Windows left.

## Why

Adding a nag, checking what's due or turning on a lock all need the app open on Android. Once a reminder
notification is dismissed, nothing shows that a nag is still overdue.

## Goals

- **App shortcuts** (long-press the launcher icon): "Add nag" opens the new-nag editor (`nag://new-nag`), "Nags
  due" opens the list (`nag://nags`).
- **Quick Settings tiles**:
  - **Quick nag** opens the new-nag editor.
  - **Nags due** shows how many nags are due now and opens the list. Active when at least one is due.
  - **Lock now** shows whether the managed app lock is on. When it's off and can be turned on, tapping turns it
    on. Otherwise (already on, no managed access, nothing selected) tapping opens the Locks page. The tile never
    turns a lock off.
- **Overdue notification**: a silent, ongoing notification for the oldest overdue nag (nagging, not snoozed,
  not in a started work period), with a running timer since it became due and the same buttons the reminder
  notification offers (Done and Snooze, or Open list and the next task for list nags). It updates or goes away
  whenever nags change and when reminders fire. Users turn it off by disabling its channel in system settings.

## Non-goals

- Android has no key scans or lock requirements, so there's no "needs a scan" path.
- No escalating wording: Android has no tone or wording tiers yet.
- No Android 16 promoted "Live Update" styling in this change.
- Windows parity.

## Approaches

1. **Reuse `nag://` routes and notification action links (picked).** Shortcuts and tiles open existing
   routes; the overdue notification reuses `ReminderCommand` actions, which are already guarded by revision
   and last alert. Small, and nothing new to parse.
2. A foreground service keeping the overdue notification alive. Rejected: needs a foreground-service type and
   permission for something a plain ongoing notification covers.
3. Glance-style dynamic shortcuts listing due nags. Rejected for now: static shortcuts match the iPhone's App
   Shortcuts and don't need refreshing.

## Shared rules (`shared/core`)

- `NagState.dueCount(now, zone)`: nags nagging now.
- `NagState.overdueFocus(now, zone)`: the oldest nagging nag that isn't snoozed or in a work period.
- `lockTileTap(managed, recorded, apps, selection)`: `Engage` only when the lock is off and can be turned on,
  otherwise `OpenLocks`.

These are Android presentation rules with commonTest coverage. They get no conformance fixture: the Swift
equivalents (`NagActivityContent`) take tones and focus filters Android doesn't have.
