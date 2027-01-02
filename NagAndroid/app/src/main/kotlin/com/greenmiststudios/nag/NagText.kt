package com.greenmiststudios.nag

import android.text.format.DateUtils
import com.greenmiststudios.nag.core.CompletedDay
import com.greenmiststudios.nag.core.DaySet
import com.greenmiststudios.nag.core.Nag
import com.greenmiststudios.nag.core.NagStatus
import com.greenmiststudios.nag.core.RepeatSummary
import com.greenmiststudios.nag.core.WEEKDAY_NAMES
import com.greenmiststudios.nag.core.elapsedMinutes
import com.greenmiststudios.nag.core.localTime
import com.greenmiststudios.nag.core.repeatSummary
import com.greenmiststudios.nag.core.status
import com.greenmiststudios.nag.core.timeText
import com.greenmiststudios.nag.core.weekdayCodes
import kotlinx.datetime.TimeZone
import java.time.DayOfWeek
import java.time.Month
import java.time.format.TextStyle
import java.util.Locale

internal fun status(nag: Nag, now: Long, zone: TimeZone, suppressed: Boolean = false): String {
    fun relative(time: Long) = DateUtils.getRelativeTimeSpanString(time, now, DateUtils.MINUTE_IN_MILLIS)
    fun elapsed(since: Long): String {
        val minutes = elapsedMinutes(since, now)
        return if (minutes < 60) "${minutes}m" else "${minutes / 60}h ${minutes % 60}m"
    }
    return when (val status = nag.status(now, zone, suppressed)) {
        NagStatus.Archived -> "Archived"
        NagStatus.ListDone -> "List done, reminders paused"
        is NagStatus.Done -> status.at?.let { "Done ${relative(it)}" } ?: "Done"
        is NagStatus.Snoozed -> "Snoozed until ${localTime(status.until, zone)}"
        is NagStatus.Started -> "Started ${elapsed(status.since)} ago" + if (status.checkingIn) " / checking in" else ""
        is NagStatus.OutsideWindow -> "Outside its hours · back ${relative(status.back)}"
        is NagStatus.Due -> {
            val due = if (status.overdue) "Overdue ${elapsed(status.since)}" else "Due now"
            val remaining = status.snoozesLeft
            if (remaining == null) due else "$due / $remaining snooze${if (remaining == 1) "" else "s"} left"
        }
        is NagStatus.DoneToday -> "Done today / next ${relative(status.next)}"
        is NagStatus.Starts -> "Starts ${relative(status.at)}"
    }
}

internal fun repeatText(nag: Nag, zone: TimeZone = TimeZone.currentSystemDefault()): String =
    when (val summary = nag.repeatSummary(zone)) {
        is RepeatSummary.Window -> "${daysLabel(summary.days)} ${timeText(summary.start)}–${timeText(summary.end)}"
        is RepeatSummary.Once -> localTime(summary.at, zone)
        is RepeatSummary.Daily -> "Daily ${timeText(summary.minute)}"
        is RepeatSummary.Weekdays -> "Weekdays ${timeText(summary.minute)}"
        is RepeatSummary.Weekly -> "${weekdayName(summary.weekday)} ${timeText(summary.minute)}"
        RepeatSummary.Custom -> "Custom"
        is RepeatSummary.EveryDays -> "Every ${summary.days} days ${timeText(summary.minute)}"
        is RepeatSummary.Monthly -> "Monthly ${timeText(summary.minute)}"
    }

internal fun daysLabel(days: DaySet) = when (days) {
    DaySet.Daily -> "Daily"
    DaySet.Weekdays -> "Weekdays"
    DaySet.Weekends -> "Weekends"
    is DaySet.Days -> days.days.joinToString(", ") { WEEKDAY_NAMES[it - 1] }
}

internal fun daysText(days: Set<Int>) = weekdayCodes(days)

internal fun completedText(time: Long, now: Long, zone: TimeZone) = when (val day = CompletedDay.of(time, now, zone)) {
    CompletedDay.Today -> "Today"
    is CompletedDay.ThisWeek -> weekdayName(day.weekday)
    is CompletedDay.Earlier -> "${Month.of(day.month).getDisplayName(TextStyle.SHORT, Locale.getDefault())} ${day.day}"
}

internal fun snoozeLabel(minutes: Int) = if (minutes % 60 == 0) {
    val hours = minutes / 60
    "$hours hour${if (hours == 1) "" else "s"}"
} else "$minutes minutes"

private fun weekdayName(isoDay: Int) = DayOfWeek.of(isoDay).getDisplayName(TextStyle.SHORT, Locale.getDefault())
