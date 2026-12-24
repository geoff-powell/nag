package com.greenmiststudios.nag.core

import kotlinx.datetime.TimeZone
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Instant

class NagRulesTest {
    private val utc = TimeZone.UTC
    private fun at(text: String) = Instant.parse(text).toEpochMilliseconds()

    @Test
    fun completesOneOffAndSkipsMissedRepeats() {
        val due = at("2026-01-31T09:00:00Z")
        val now = at("2026-03-01T10:00:00Z")
        val nag = Nag("1", "Reminder", Schedule(due))
        assertNull(nag.complete(now, utc).reminder(now, null, utc))

        val monthly = nag.copy(schedule = Schedule(due, Repeat.Monthly, monthDay = 31))
        assertEquals(at("2026-02-28T09:00:00Z"), monthly.complete(due, utc).due)
        assertEquals(at("2026-03-31T09:00:00Z"), monthly.complete(now, utc).due)
    }

    @Test
    fun retainsLocalTimeAcrossDaylightSaving() {
        val zone = TimeZone.of("America/New_York")
        val before = at("2026-03-07T14:00:00Z")
        assertEquals(at("2026-03-08T13:00:00Z"), Schedule(before, Repeat.Daily).next(before, zone))
    }

    @Test
    fun overnightQuietHoursDeferTheAlarm() {
        val due = at("2026-01-30T23:00:00Z")
        val quiet = QuietHours(22 * 60, 7 * 60)
        val nag = Nag("1", "Reminder", Schedule(due))
        val end = at("2026-01-31T07:00:00Z")
        assertEquals(end, nag.reminder(due, quiet, utc))
        assertEquals(end, nag.reminder(end - 1, quiet, utc))
        assertEquals(end, nag.reminder(end, quiet, utc))
    }

    @Test
    fun snoozeAndStartDeferAndCompletionResetsProgress() {
        val due = at("2026-01-31T09:00:00Z")
        val nag = Nag("1", "Reminder", Schedule(due, Repeat.Daily), snoozeLimit = 1)
        val snoozed = nag.snooze(due)
        assertFalse(snoozed.canSnooze(due))
        assertEquals(due + 10 * 60_000L, snoozed.reminder(due, null, utc))
        val started = snoozed.start(due)
        assertEquals(due + 25 * 60_000L, started.reminder(due, null, utc))
        val completed = started.complete(due, utc)
        assertEquals(0, completed.snoozes)
        assertNull(completed.started)
        assertNull(completed.snoozed)
        assertEquals(NagState(listOf(completed)), NagState.decode(NagState(listOf(completed)).encode()))
    }

    @Test
    fun escalationUsesOverdueTimeAndMinimumInterval() {
        val due = at("2026-01-31T09:00:00Z")
        val now = due + 2 * 3_600_000L
        val nag = Nag("1", "Reminder", Schedule(due), interval = 20, lastAlert = now)
        assertEquals(now + 20 * 60_000L, nag.reminder(now, null, utc))
        assertEquals(now + 675_000L, nag.copy(escalation = Escalation.Gentle).reminder(now, null, utc))
        assertEquals(now + 75_000L, nag.copy(escalation = Escalation.Relentless).reminder(now, null, utc))
    }

    // Pins Android's current behaviour, which differs from Swift (see docs/kmp/rule-inventory.md, section 2):
    // overdue time runs from the nag start after a snooze or work window, not from the occurrence start.
    @Test
    fun escalationRestartsAfterSnoozeAndWorkWindow() {
        val due = at("2026-01-31T09:00:00Z")
        val lastAlert = due + 90 * 60_000L
        val nag = Nag("1", "Reminder", Schedule(due), interval = 15, escalation = Escalation.Relentless, lastAlert = lastAlert)
        // 90 minutes overdue from due: three halvings.
        assertEquals(lastAlert + 112_500L, nag.reminder(lastAlert, null, utc))
        // Snoozed until 60 minutes after due: 30 minutes overdue, one halving.
        assertEquals(lastAlert + 450_000L, nag.copy(snoozed = due + 60 * 60_000L).reminder(lastAlert, null, utc))
        // Started 10 minutes after due with a 25-minute work window: 55 minutes overdue, one halving.
        assertEquals(lastAlert + 450_000L, nag.copy(started = due + 10 * 60_000L, workMinutes = 25).reminder(lastAlert, null, utc))
    }
    @Test
    fun groupsFollowAppleOccurrenceStatus() {
        val now = at("2026-01-31T09:00:00Z")
        val due = Nag("1", "Due", Schedule(now))
        val repeating = Nag("2", "Repeating", Schedule(now, Repeat.Daily)).complete(now, utc)
        val later = Nag("3", "Later", Schedule(now + 60_000))
        val archived = due.copy(id = "4", archived = true)
        val groups = NagState(listOf(later, archived, repeating, due.snooze(now))).groups(now, utc)
        assertEquals(listOf("1"), groups.now.map { it.id })
        assertEquals(listOf("3"), groups.later.map { it.id })
        assertEquals(emptyList(), groups.future.map { it.id })
        assertEquals(listOf("2"), groups.done.map { it.id })
        assertEquals(listOf("4"), groups.archived.map { it.id })
        assertNull(archived.reminder(now, null, utc))
    }

    @Test
    fun nagsStartingBeyond24HoursAreFuture() {
        val now = at("2026-01-31T09:00:00Z")
        val edge = Nag("1", "Edge", Schedule(now + FUTURE_HORIZON))
        val beyond = Nag("2", "Beyond", Schedule(now + FUTURE_HORIZON + 60_000))
        val farther = Nag("3", "Farther", Schedule(now + 3 * FUTURE_HORIZON))
        val groups = NagState(listOf(farther, beyond, edge)).groups(now, utc)
        assertEquals(listOf("1"), groups.later.map { it.id })
        assertEquals(listOf("2", "3"), groups.future.map { it.id })
    }

    @Test
    fun newlyCreatedRepeatingNagWithoutACompletionStaysOpen() {
        val now = at("2026-01-05T21:00:00Z")
        val nag = Nag("1", "Meds", Schedule(at("2026-01-06T08:00:00Z"), Repeat.Daily), due = at("2026-01-06T08:00:00Z"))
        assertFalse(nag.wasCompleted(now, utc))
        assertFalse(nag.showsFinishedCheck(now, utc))
        assertFalse(nag.isDoneTodayAwaitingNextWindow(now, utc))
    }

    @Test
    fun windowedNagCompletedTodayAwaitsTheNextWindow() {
        val window = NagWindow(9 * 60 + 30, 17 * 60, (1..7).toSet(), 30)
        val due = at("2026-01-05T09:30:00Z")
        val nag = Nag("w", "Stand up", Schedule(due, Repeat.Custom, slots = listOf(Slot(window.startMinute, window.weekdays))),
            due = due, window = window)
        val done = nag.complete(at("2026-01-05T11:00:00Z"), utc)
        val later = at("2026-01-05T12:00:00Z")
        assertTrue(done.isDoneTodayAwaitingNextWindow(later, utc))
        assertFalse(done.showsFinishedCheck(later, utc))
        assertFalse(done.isDoneTodayAwaitingNextWindow(at("2026-01-06T09:30:00Z"), utc))
    }
}
