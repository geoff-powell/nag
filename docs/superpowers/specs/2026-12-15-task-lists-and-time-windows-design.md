# Task lists, tags and time-window nags (#81)

The rules every platform (iPhone, Mac, Android, Windows) follows. Platform UI follows the mockups in
the issue, adapted to each platform's conventions.

## Data

- **TaskList**: `id`, `title`, `tagIDs` (ordered, no duplicates), `items` (ordered), `stopNagWhenDone`
  (default `true`), `createdAt`, `updatedAt`, `deletedItems` (item ID → deletion time, for sync; only
  where the platform syncs).
- **TaskItem**: `id`, `title`, `completedAt?`, `createdAt`, `updatedAt`.
- **ListTag**: `id`, `name`, `colorName`, `updatedAt`. Colors come from a fixed palette that avoids the
  status colors (orange, indigo, blue, green): `red`, `pink`, `purple`, `yellow`, `brown`, `teal`,
  `gray`. Unknown color names show as `gray`.
- **Nag** gains optional `listID` and optional `window`:
  `NagWindow { startMinute, endMinute, weekdays, intervalMinutes }`. Minutes are after local midnight.
  Weekdays use the platform's existing numbering for custom times. `intervalMinutes` is 5…240.
- The app state gains `lists` and `tags`. Every new field decodes as absent/empty from older files, and
  files written by the new build still decode in older builds (unknown keys are ignored).

## Lists

- Progress is `done / total`. A list is **complete** when it has at least one task and every task is
  done. An empty list is not complete.
- The detail shows **Open** (in list order, reorderable) and then **Done**, ordered by `completedAt`,
  newest first. Completing a task never removes it. Un-ticking a task moves it back to Open at its list
  position.
- Adding a task appends it to the end, open. Renaming a list, editing tags, adding, ticking, reordering
  or deleting tasks bumps `updatedAt`.
- Deleting a list unlinks its nag (the nag stays). Deleting a tag removes it from every list (lists stay).
- Tag filter on the Lists tab: `All` or one tag. A list matches when it has that tag.

## Linking

- A list has at most one nag; a nag links to at most one list. Linking nag N to list L first clears
  `listID` on any other nag that points at L, then sets `N.listID = L`.
- "Nag me about this list" creates a normal nag titled after the list and links it. Turning it off
  unlinks (and deletes the nag only if it was created from the list editor in the same edit session;
  otherwise it just unlinks).
- **Ticking off a task** marks the linked nag as started (`startedAt = now`, or the platform's
  equivalent "Start"), if the nag is outstanding. This gives it a work period with no escalation.
- **Stop when list is done**: while the linked list is complete and `stopNagWhenDone` is on, the nag is
  suppressed. It schedules no reminders and doesn't count as due for locks or badges. Reminders that
  are already pending are cancelled as soon as the last task is ticked off. Adding an open task (or
  un-ticking one) lifts the suppression and the nag resumes its normal schedule.

## Notification for a linked nag

- Body: `"<done> of <total> done. Next: <first open task>"`. When nothing is open:
  `"<done> of <total> done."`. Later reminders append the normal escalating line after the progress
  line.
- Actions: **Open list** (tap / foreground), **Tick off next task** (completes the first open task, in
  list order, and marks the nag started), **Snooze**.
- The nag row shows `☑️ done/total` in its subtitle; the nag editor has a **List** row linking to it.

## Time window

A window makes a nag repeat on the chosen weekdays and remind every `intervalMinutes` between
`startMinute` and `endMinute`.

- A window instance starts at `startMinute` on a chosen weekday and lasts
  `(endMinute - startMinute + 1440) % 1440` minutes. An end before the start crosses midnight; the
  instance belongs to the weekday it starts on (the same rule as lock schedules). Equal start and end
  is invalid.
- Fires inside an instance: the first at `max(instanceStart, nag's resume time)` (resume time covers
  snooze and work periods), then each next one after the escalated interval, where "overdue" is
  measured from the **instance start**. Fires after the instance end are dropped. The end is
  inclusive: 9:30 AM–5:00 PM every 30 minutes gives 16 reminders, the last at 5:00 PM.
- Nothing fires outside an instance or on an unselected day. Quiet hours still win: a fire inside quiet
  hours moves to the quiet-hours end, and is dropped if that's past the instance end.
- Marking the nag done ends that day's instance: the next occurrence is the start of the next instance
  that begins after now. If an instance passes without the nag being done, the nag stays outstanding
  and the next instance nags again with escalation reset to the instance start.
- A windowed nag is "nagging" (due for locks, red badge) only while inside an instance.
- Summary text, e.g. `"Every weekday, 9:30 AM–5:00 PM, every 30 minutes. 16 reminders a day, last one at
  5:00 PM."`. Reminders a day = `floor(duration / interval) + 1`; the last one is at
  `start + floor(duration / interval) * interval`. Use "1 reminder a day" for one.
- Repeating system notifications (iOS `every` triggers) are never used for windowed nags. Plan only one-off
  reminders, at most two days ahead, and rely on the regular re-plan for the rest.

### Apple backwards compatibility

On Apple platforms a windowed nag uses `repeatRule = .custom` with
`times = [NagTime(minute: startMinute, weekdays: weekdays)]` alongside `window`. Older builds ignore
`window` and see a once-a-day custom nag at the window start, so their decoding and scheduling still
work.

## Sync (Apple only)

Lists and tags sync through iCloud key-value storage under `nag.lists.v1`, separately from nags.

- Lists: the copy with the later `updatedAt` wins for title, tags, order and `stopNagWhenDone`. Items
  merge by ID: the later `updatedAt` wins, ties go to the done copy. Items only one side has are kept
  unless tombstoned in `deletedItems`, and are appended by `createdAt`.
- Tags: the later `updatedAt` wins.
- Deleted lists and tags are tombstoned for 30 days, like nags.

Android and Windows keep lists in their own local storage and don't sync.
