package com.greenmiststudios.nag.core

import kotlinx.datetime.*
import kotlin.time.Instant

/** What a nag's status line says, in priority order. Each client formats it in its own language. */
sealed interface NagStatus {
    data object Archived : NagStatus
    /** Linked to a finished list that stops its nag when done. */
    data object ListDone : NagStatus
    data class Done(val at: Long?) : NagStatus
    data class Snoozed(val until: Long) : NagStatus
    data class Started(val since: Long, val checkingIn: Boolean) : NagStatus
    /** Due, but outside its time window until [back]. */
    data class OutsideWindow(val back: Long) : NagStatus
    /** Due since [since]; [overdue] once a minute has passed. [snoozesLeft] is null without a limit. */
    data class Due(val since: Long, val overdue: Boolean, val snoozesLeft: Int?) : NagStatus
    data class DoneToday(val next: Long) : NagStatus
    data class Starts(val at: Long) : NagStatus
}

fun Nag.status(now: Long, zone: TimeZone, suppressed: Boolean = false): NagStatus {
    val started = started
    val snoozed = snoozed
    val back = window?.takeIf { due <= now && !it.contains(now, zone) }?.instances(now, zone)?.firstOrNull()
    return when {
        archived -> NagStatus.Archived
        suppressed && !completed -> NagStatus.ListDone
        completed -> NagStatus.Done(lastCompleted)
        snoozed != null && snoozed > now -> NagStatus.Snoozed(snoozed)
        started != null -> NagStatus.Started(started, now >= started + workMinutes * 60_000L)
        back != null -> NagStatus.OutsideWindow(back.start)
        due <= now -> NagStatus.Due(due, now - due >= 60_000,
            snoozeLimit?.let { (it - snoozes).coerceAtLeast(0) })
        wasCompleted(now, zone) -> NagStatus.DoneToday(due)
        else -> NagStatus.Starts(due)
    }
}

/** Whole minutes from [since] to [now], never negative. */
fun elapsedMinutes(since: Long, now: Long) = ((now - since) / 60_000).coerceAtLeast(0)

/** Named groups of ISO weekdays. */
sealed interface DaySet {
    data object Daily : DaySet
    data object Weekdays : DaySet
    data object Weekends : DaySet
    data class Days(val days: List<Int>) : DaySet

    companion object {
        fun of(days: Set<Int>): DaySet = when (days) {
            (1..7).toSet() -> Daily
            (1..5).toSet() -> Weekdays
            setOf(6, 7) -> Weekends
            else -> Days(days.sorted())
        }
    }
}

/** How a nag repeats, for a one-line summary. Times are minutes of the day in the given zone. */
sealed interface RepeatSummary {
    data class Window(val days: DaySet, val start: Int, val end: Int) : RepeatSummary
    data class Once(val at: Long) : RepeatSummary
    data class Daily(val minute: Int) : RepeatSummary
    data class Weekdays(val minute: Int) : RepeatSummary
    /** [weekday] is an ISO day number. */
    data class Weekly(val weekday: Int, val minute: Int) : RepeatSummary
    data object Custom : RepeatSummary
    data class EveryDays(val days: Int, val minute: Int) : RepeatSummary
    data class Monthly(val minute: Int) : RepeatSummary
}

fun Nag.repeatSummary(zone: TimeZone): RepeatSummary {
    window?.let { return RepeatSummary.Window(DaySet.of(it.weekdays), it.startMinute, it.endMinute) }
    val local = Instant.fromEpochMilliseconds(schedule.anchor).toLocalDateTime(zone)
    val minute = local.hour * 60 + local.minute
    return when (schedule.repeat) {
        Repeat.Once -> RepeatSummary.Once(due)
        Repeat.Daily -> RepeatSummary.Daily(minute)
        Repeat.Weekdays -> RepeatSummary.Weekdays(minute)
        Repeat.Weekly -> RepeatSummary.Weekly(local.dayOfWeek.isoDayNumber, minute)
        Repeat.Custom -> RepeatSummary.Custom
        Repeat.EveryDays -> RepeatSummary.EveryDays(schedule.intervalDays, minute)
        Repeat.Monthly -> RepeatSummary.Monthly(minute)
    }
}

/** When a task was completed, relative to today. */
sealed interface CompletedDay {
    data object Today : CompletedDay
    /** Within the last week; [weekday] is an ISO day number. */
    data class ThisWeek(val weekday: Int) : CompletedDay
    data class Earlier(val month: Int, val day: Int) : CompletedDay

    companion object {
        fun of(time: Long, now: Long, zone: TimeZone): CompletedDay {
            val day = Instant.fromEpochMilliseconds(time).toLocalDateTime(zone).date
            val today = Instant.fromEpochMilliseconds(now).toLocalDateTime(zone).date
            return when {
                day == today -> Today
                day > today.minus(7, DateTimeUnit.DAY) -> ThisWeek(day.dayOfWeek.isoDayNumber)
                else -> Earlier(day.month.number, day.day)
            }
        }
    }
}
