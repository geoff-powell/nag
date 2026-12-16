package com.greenmiststudios.nag.core

import kotlinx.datetime.*
import kotlinx.serialization.Serializable
import kotlin.time.Instant

internal fun localAt(day: LocalDate, minute: Int, zone: TimeZone) = day.atTime(minute / 60, minute % 60)
    .toInstant(zone).toEpochMilliseconds()

/** Window instance from [start] to [end] inclusive, in epoch milliseconds. */
data class WindowInstance(val start: Long, val end: Long)

@Serializable
data class NagWindow(
    val startMinute: Int,
    val endMinute: Int,
    val weekdays: Set<Int> = (1..7).toSet(),
    val intervalMinutes: Int = 30,
) {
    val valid: Boolean get() = startMinute != endMinute && startMinute in 0 until 1440 && endMinute in 0 until 1440 &&
        intervalMinutes in 5..240 && weekdays.isNotEmpty() && weekdays.all { it in 1..7 }
    val duration: Int get() = (endMinute - startMinute + 1440) % 1440
    val remindersPerDay: Int get() = duration / intervalMinutes + 1
    val lastMinute: Int get() = (startMinute + duration / intervalMinutes * intervalMinutes) % 1440

    /** Instances that end at or after [from], earliest first. An instance belongs to the weekday it starts on. */
    fun instances(from: Long, zone: TimeZone): Sequence<WindowInstance> {
        if (!valid) return emptySequence()
        val first = Instant.fromEpochMilliseconds(from).toLocalDateTime(zone).date.minus(1, DateTimeUnit.DAY)
        return (0..8).asSequence().mapNotNull { offset ->
            val day = first.plus(offset, DateTimeUnit.DAY)
            if (day.dayOfWeek.isoDayNumber !in weekdays) return@mapNotNull null
            val endDay = if (endMinute < startMinute) day.plus(1, DateTimeUnit.DAY) else day
            WindowInstance(localAt(day, startMinute, zone), localAt(endDay, endMinute, zone))
        }.filter { it.end >= from }
    }

    fun contains(time: Long, zone: TimeZone) = instances(time, zone).firstOrNull()?.let { it.start <= time } == true

    fun nextStart(after: Long, zone: TimeZone) = instances(after, zone).firstOrNull { it.start > after }?.start

    fun summary(time: (Int) -> String = ::clockText): String {
        val days = when (weekdays) {
            (1..7).toSet() -> "Every day"
            (1..5).toSet() -> "Every weekday"
            setOf(6, 7) -> "Every weekend"
            else -> "Every " + weekdays.sorted().joinToString(", ") { WEEKDAY_NAMES[it - 1] }
        }
        val count = if (remindersPerDay == 1) "1 reminder a day."
            else "$remindersPerDay reminders a day, last one at ${time(lastMinute)}."
        return "$days, ${time(startMinute)}–${time(endMinute)}, every $intervalMinutes minutes. $count"
    }
}

val WEEKDAY_NAMES = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")

fun clockText(minute: Int): String {
    val hour = minute / 60 % 12
    return "${if (hour == 0) 12 else hour}:${(minute % 60).toString().padStart(2, '0')} " +
        if (minute < 720) "AM" else "PM"
}
