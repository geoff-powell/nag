package com.greenmiststudios.nag.core

import kotlinx.datetime.TimeZone
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.time.Instant

class DescriptionsTest {
    private val utc = TimeZone.UTC
    private fun at(text: String) = Instant.parse(text).toEpochMilliseconds()
    private val now = at("2026-01-15T12:00:00Z") // Thursday
    private val minute = 60_000L

    @Test
    fun statusFollowsItsPriorityOrder() {
        val due = Nag("n", "T", Schedule(now - 45 * minute), snoozeLimit = 3, snoozes = 1)
        assertEquals(NagStatus.Archived, due.copy(archived = true).status(now, utc, suppressed = true))
        assertEquals(NagStatus.ListDone, due.status(now, utc, suppressed = true))
        assertEquals(NagStatus.Done(now - minute), due.copy(completed = true, lastCompleted = now - minute)
            .status(now, utc, suppressed = true))
        assertEquals(NagStatus.Done(null), due.copy(completed = true).status(now, utc))
        assertEquals(NagStatus.Snoozed(now + 5 * minute), due.copy(snoozed = now + 5 * minute).status(now, utc))
        assertEquals(NagStatus.Due(now - 45 * minute, true, 2), due.copy(snoozed = now - minute).status(now, utc))
        assertEquals(NagStatus.Started(now - 10 * minute, false), due.copy(started = now - 10 * minute).status(now, utc))
        assertEquals(NagStatus.Started(now - 25 * minute, true), due.copy(started = now - 25 * minute).status(now, utc))
        assertEquals(NagStatus.Due(now - 30_000, false, null),
            due.copy(due = now - 30_000, snoozeLimit = null).status(now, utc))
        assertEquals(NagStatus.Due(now - 45 * minute, true, 0), due.copy(snoozes = 5).status(now, utc))
        assertEquals(NagStatus.DoneToday(now + 60 * minute),
            due.copy(due = now + 60 * minute, lastCompleted = now - 60 * minute).status(now, utc))
        assertEquals(NagStatus.Starts(now + 60 * minute),
            due.copy(due = now + 60 * minute, lastCompleted = now - 24 * 60 * minute).status(now, utc))
    }

    @Test
    fun statusSaysWhenAWindowedNagIsBack() {
        // 14:00-16:00 every day; it's 12:00, so the next window starts at 14:00 today.
        val nag = Nag("n", "T", Schedule(now - minute), window = NagWindow(14 * 60, 16 * 60))
        assertEquals(NagStatus.OutsideWindow(at("2026-01-15T14:00:00Z")), nag.status(now, utc))
        val inside = nag.copy(window = NagWindow(11 * 60, 16 * 60))
        assertEquals(NagStatus.Due(now - minute, true, null), inside.status(now, utc))
    }

    @Test
    fun elapsedMinutesNeverGoNegative() {
        assertEquals(90, elapsedMinutes(now - 90 * minute - 59_000, now))
        assertEquals(0, elapsedMinutes(now + minute, now))
    }

    @Test
    fun namesDaySets() {
        assertEquals(DaySet.Daily, DaySet.of((1..7).toSet()))
        assertEquals(DaySet.Weekdays, DaySet.of((1..5).toSet()))
        assertEquals(DaySet.Weekends, DaySet.of(setOf(7, 6)))
        assertEquals(DaySet.Days(listOf(1, 3)), DaySet.of(setOf(3, 1)))
    }

    @Test
    fun summarizesEachRepeat() {
        val newYork = TimeZone.of("America/New_York")
        val anchor = at("2026-01-15T14:30:00Z") // 09:30 Thursday in New York
        fun summary(repeat: Repeat, zone: TimeZone = newYork) =
            Nag("n", "T", Schedule(anchor, repeat, intervalDays = 3)).repeatSummary(zone)
        assertEquals(RepeatSummary.Once(anchor), summary(Repeat.Once))
        assertEquals(RepeatSummary.Daily(570), summary(Repeat.Daily))
        assertEquals(RepeatSummary.Daily(870), summary(Repeat.Daily, utc))
        assertEquals(RepeatSummary.Weekdays(570), summary(Repeat.Weekdays))
        assertEquals(RepeatSummary.Weekly(4, 570), summary(Repeat.Weekly))
        assertEquals(RepeatSummary.Custom, summary(Repeat.Custom))
        assertEquals(RepeatSummary.EveryDays(3, 570), summary(Repeat.EveryDays))
        assertEquals(RepeatSummary.Monthly(570), summary(Repeat.Monthly))
        assertEquals(RepeatSummary.Window(DaySet.Weekdays, 540, 1020),
            Nag("n", "T", Schedule(anchor), window = NagWindow(540, 1020, (1..5).toSet())).repeatSummary(newYork))
    }

    @Test
    fun describesCompletionDays() {
        assertEquals(CompletedDay.Today, CompletedDay.of(now - 11 * 60 * minute, now, utc))
        assertEquals(CompletedDay.ThisWeek(3), CompletedDay.of(at("2026-01-14T23:00:00Z"), now, utc))
        assertEquals(CompletedDay.ThisWeek(5), CompletedDay.of(at("2026-01-09T00:00:00Z"), now, utc))
        assertEquals(CompletedDay.Earlier(1, 8), CompletedDay.of(at("2026-01-08T23:59:00Z"), now, utc))
    }
}
