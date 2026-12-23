package com.greenmiststudios.nag.core

import kotlinx.datetime.TimeZone
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Instant

class NagWindowTest {
    private val utc = TimeZone.UTC
    private fun at(text: String) = Instant.parse(text).toEpochMilliseconds()

    // 2026-01-05 is a Monday.
    private val monday = at("2026-01-05T09:30:00Z")
    private val workday = NagWindow(9 * 60 + 30, 17 * 60, (1..5).toSet(), 30)
    private fun windowed(window: NagWindow = workday, escalation: Escalation = Escalation.Steady) =
        Nag("w", "Stretch", Schedule(monday, Repeat.Custom, slots = listOf(Slot(window.startMinute, window.weekdays))),
            due = monday, escalation = escalation, window = window)

    private fun fires(nag: Nag, from: Long, until: Long, quiet: QuietHours? = null): List<Long> {
        var current = nag
        val fired = mutableListOf<Long>()
        var now = from
        while (true) {
            val next = current.reminder(now, quiet, utc) ?: break
            if (next > until) break
            fired += next
            current = current.copy(lastAlert = next)
            now = next
        }
        return fired
    }

    @Test
    fun lateDeliveryPastTheEndSkipsToTheNextInstance() {
        val nag = windowed().copy(lastAlert = at("2026-01-05T16:30:00Z"))
        val tuesday = at("2026-01-06T09:30:00Z")
        assertEquals(tuesday, nag.reminder(at("2026-01-05T17:00:30Z"), null, utc))
        assertEquals(tuesday, nag.reminder(at("2026-01-05T17:00:01Z"), null, utc))
        val after = nag.copy(lastAlert = at("2026-01-05T17:00:00Z")).reminder(at("2026-01-05T17:00:01Z"), null, utc)
        assertEquals(tuesday, after)
    }

    @Test
    fun nominalSlotsSurviveLateDelivery() {
        var current = windowed()
        var now = monday
        val fired = mutableListOf<Long>()
        while (true) {
            val r = current.reminder(now, null, utc) ?: break
            if (r > at("2026-01-05T23:59:00Z")) break
            fired += r
            now = r + 5_000L
            current = current.copy(lastAlert = minOf(r, now))
        }
        assertEquals(16, fired.size)
        assertEquals(at("2026-01-05T17:00:00Z"), fired.last())
    }

    @Test
    fun endIsInclusiveAndSummaryCountsReminders() {
        val fired = fires(windowed(), monday - 3_600_000L, at("2026-01-05T23:59:00Z"))
        assertEquals(16, fired.size)
        assertEquals(monday, fired.first())
        assertEquals(at("2026-01-05T17:00:00Z"), fired.last())
        assertEquals(16, workday.remindersPerDay)
        assertEquals(17 * 60, workday.lastMinute)
        assertEquals("Every weekday, 9:30 AM–5:00 PM, every 30 minutes. 16 reminders a day, last one at 5:00 PM.",
            workday.summary())
        val single = NagWindow(9 * 60, 10 * 60, setOf(1, 3), 240)
        assertEquals("Every Mon, Wed, 9:00 AM–10:00 AM, every 240 minutes. 1 reminder a day.", single.summary())
        assertEquals(9 * 60, single.lastMinute)
    }

    @Test
    fun nothingFiresOutsideTheWindowOrOnUnselectedDays() {
        val friday = windowed().copy(due = at("2026-01-09T09:30:00Z"),
            lastAlert = at("2026-01-09T17:00:00Z"))
        assertEquals(at("2026-01-12T09:30:00Z"), friday.reminder(at("2026-01-09T17:00:00Z"), null, utc))
        val nag = windowed()
        assertEquals(monday, nag.reminder(at("2026-01-05T06:00:00Z"), null, utc))
        assertFalse(nag.nagging(at("2026-01-05T08:00:00Z"), utc))
        assertTrue(nag.nagging(at("2026-01-05T12:00:00Z"), utc))
        assertFalse(nag.nagging(at("2026-01-05T17:01:00Z"), utc))
    }

    @Test
    fun windowCrossingMidnightBelongsToItsStartDay() {
        val late = NagWindow(22 * 60, 2 * 60, setOf(5), 60)
        assertEquals(240, late.duration)
        assertEquals(5, late.remindersPerDay)
        val friday = at("2026-01-09T22:00:00Z")
        val nag = windowed(late).copy(due = friday)
        assertTrue(late.contains(at("2026-01-10T01:30:00Z"), utc))
        assertFalse(late.contains(at("2026-01-10T22:30:00Z"), utc))
        val fired = fires(nag, friday, at("2026-01-11T00:00:00Z"))
        assertEquals(5, fired.size)
        assertEquals(at("2026-01-10T02:00:00Z"), fired.last())
        assertEquals(at("2026-01-16T22:00:00Z"), nag.copy(lastAlert = fired.last()).reminder(fired.last(), null, utc))
    }

    @Test
    fun escalationIsMeasuredFromTheInstanceStart() {
        val nag = windowed(workday.copy(intervalMinutes = 60), Escalation.Relentless)
        val alert = monday + 60 * 60_000L
        assertEquals(alert + 15 * 60_000L, nag.copy(lastAlert = alert).reminder(alert, null, utc))
        val snoozed = nag.copy(snoozed = monday + 7 * 60_000L)
        assertEquals(monday + 7 * 60_000L, snoozed.reminder(monday, null, utc))
    }

    @Test
    fun missedInstanceKeepsTheNagOutstandingAndResetsEscalation() {
        val nag = windowed(escalation = Escalation.Relentless).copy(lastAlert = at("2026-01-05T17:00:00Z"))
        val evening = at("2026-01-05T18:00:00Z")
        val tuesday = at("2026-01-06T09:30:00Z")
        assertEquals(tuesday, nag.reminder(evening, null, utc))
        assertTrue(nag.nagging(tuesday + 60_000L, utc))
        val next = nag.copy(lastAlert = tuesday).reminder(tuesday, null, utc)
        assertEquals(tuesday + 30 * 60_000L, next)
    }

    @Test
    fun quietHoursWinAndDropFiresPastTheEnd() {
        val evening = NagWindow(21 * 60, 23 * 60, (1..7).toSet(), 30)
        val quiet = QuietHours(22 * 60, 7 * 60)
        val nag = windowed(evening).copy(due = at("2026-01-05T21:00:00Z"))
        val fired = fires(nag, at("2026-01-05T20:00:00Z"), at("2026-01-06T23:59:00Z"), quiet)
        assertEquals(listOf("2026-01-05T21:00:00Z", "2026-01-05T21:30:00Z", "2026-01-06T21:00:00Z",
            "2026-01-06T21:30:00Z").map(::at), fired)
        val lunch = QuietHours(12 * 60, 13 * 60)
        val noon = at("2026-01-05T12:00:00Z")
        assertEquals(at("2026-01-05T13:00:00Z"),
            windowed().copy(lastAlert = noon - 30 * 60_000L).reminder(noon - 30 * 60_000L, lunch, utc))
    }

    @Test
    fun doneEndsTodaysInstance() {
        val now = at("2026-01-05T10:00:00Z")
        val done = windowed().complete(now, utc)
        assertFalse(done.completed)
        assertEquals(at("2026-01-06T09:30:00Z"), done.due)
        assertEquals(at("2026-01-06T09:30:00Z"), done.reminder(now, null, utc))
        assertFalse(done.nagging(now + 60_000L, utc))
        val friday = windowed().copy(due = at("2026-01-09T09:30:00Z")).complete(at("2026-01-09T12:00:00Z"), utc)
        assertEquals(at("2026-01-12T09:30:00Z"), friday.due)
    }

    @Test
    fun savingInsideAWindowNagsFromTheCurrentInstance() {
        val now = at("2026-01-05T11:10:00Z")
        val saved = NagState().save(windowed().copy(due = 0), now, utc).nags.single()
        assertEquals(monday, saved.due)
        assertEquals(now, saved.reminder(now, null, utc))
        val after = NagState().save(windowed(), at("2026-01-05T18:00:00Z"), utc).nags.single()
        assertEquals(at("2026-01-06T09:30:00Z"), after.due)
    }

    @Test
    fun invalidWindowsHaveNoInstances() {
        assertFalse(NagWindow(600, 600).valid)
        assertFalse(NagWindow(600, 700, intervalMinutes = 4).valid)
        assertFalse(NagWindow(600, 700, emptySet()).valid)
        assertEquals(0, NagWindow(600, 600).instances(monday, utc).count())
        assertNull(windowed(NagWindow(600, 600)).reminder(monday, null, utc))
    }
}
