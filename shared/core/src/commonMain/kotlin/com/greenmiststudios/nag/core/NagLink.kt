package com.greenmiststudios.nag.core

import kotlinx.datetime.*
import kotlinx.datetime.format.DateTimeComponents
import kotlinx.datetime.format.char
import kotlinx.datetime.format.optional
import kotlinx.datetime.format.parse
import kotlin.time.Instant
import kotlin.uuid.ExperimentalUuidApi
import kotlin.uuid.Uuid

/** Ranges every client accepts for user and link input. */
object NagLimits {
    val INTERVAL_DAYS = 1..3650
    val MONTH_DAY = 1..31
    val MINUTES = 1..1440
    val SNOOZE_LIMIT = 0..1000
}

/** Snooze lengths offered in the app, in minutes. */
val SNOOZE_CHOICES = listOf(5, 15, 60)

/** A route named by a `nag://` link's host, or its path when there is no host. */
sealed interface NagRoute {
    data object Nags : NagRoute
    data object NewNag : NagRoute
    data class Nag(val id: String?) : NagRoute
    data object Add : NagRoute
    data object Lists : NagRoute
    data class List(val id: String?) : NagRoute
    data object Locks : NagRoute
    data object Scan : NagRoute
    data object Unknown : NagRoute

    companion object {
        fun of(host: String?, path: String?, id: String?): NagRoute = when ((host ?: path?.trim('/'))?.lowercase()) {
            "nags" -> Nags
            "new-nag", "newnag" -> NewNag
            "nag" -> Nag(id)
            "add", "new" -> Add
            "lists" -> Lists
            "list" -> List(id)
            "locks", "unlock" -> Locks
            "scan" -> Scan
            else -> Unknown
        }
    }
}

/** Why a nag can't be shared as a `nag://add` link. */
enum class ShareProblem { TimeWindow, MixedWeekdays }

/** Builds and reads `nag://` links. Query values are percent-encoded the way Android's `Uri.Builder` does. */
object NagLink {
    fun nag(id: String) = "nag://nag?id=${encode(id)}"

    fun list(id: String) = "nag://list?id=${encode(id)}"

    /** The link a notification action carries, guarded by the nag's revision and last alert. */
    fun action(nag: Nag, listId: String? = null, itemId: String? = null) = buildString {
        append(nag(nag.id))
        append("&revision=").append(encode(nag.revision.toString()))
        append("&alert=").append(encode(nag.lastAlert.toString()))
        if (listId != null) append("&list=").append(encode(listId))
        if (itemId != null) append("&item=").append(encode(itemId))
    }

    fun shareProblem(nag: Nag): ShareProblem? = when {
        nag.window != null -> ShareProblem.TimeWindow
        // Nag links carry one weekday set for all custom times.
        nag.schedule.repeat == Repeat.Custom && nag.schedule.slots.map { it.days }.distinct().size > 1 ->
            ShareProblem.MixedWeekdays
        else -> null
    }

    /** A `nag://add` link that recreates [nag], or null when [shareProblem] isn't null. */
    fun share(nag: Nag, zone: TimeZone): String? {
        if (shareProblem(nag) != null) return null
        val schedule = nag.schedule
        val values = mutableListOf(
            "title" to nag.title,
            "notes" to nag.notes,
            "at" to localTime(schedule.anchor, zone).replace(' ', 'T'),
            "every" to nag.interval.toString(),
            "escalation" to nag.escalation.name.lowercase(),
            "snooze" to nag.snoozeMinutes.toString(),
            "snoozes" to (nag.snoozeLimit?.toString() ?: "unlimited"),
            "repeat" to if (schedule.repeat == Repeat.EveryDays) "every_days" else schedule.repeat.name.lowercase(),
        )
        if (schedule.repeat == Repeat.EveryDays) values += "every_days" to schedule.intervalDays.toString()
        if (schedule.repeat == Repeat.Monthly) values += "month_day" to schedule.monthDay.toString()
        if (schedule.repeat == Repeat.Custom) {
            values += "times" to schedule.slots.joinToString(",") { timeText(it.minute) }
            values += "days" to weekdayCodes(schedule.slots.first().days)
        }
        nag.link?.let { values += "link" to it }
        return "nag://add?" + values.joinToString("&") { (key, value) -> "${encode(key)}=${encode(value)}" }
    }

    /**
     * Reads a `nag://add` link's query into a nag. An existing nag with the same `source` and `id` is updated
     * in place. Throws [IllegalArgumentException] or [IllegalStateException] with a user-facing message.
     */
    @OptIn(ExperimentalUuidApi::class)
    fun nagFrom(
        query: Map<String, String?>,
        now: Long,
        zone: TimeZone,
        existing: kotlin.collections.List<Nag>,
        newId: () -> String = { Uuid.random().toString() },
    ): Nag {
        val values = query.entries.associate { it.key.lowercase() to it.value?.trim() }
        fun value(vararg names: String) = names.firstNotNullOfOrNull { values[it]?.takeIf(String::isNotBlank) }
        fun int(range: IntRange, vararg names: String) = value(*names)?.let { number(it, range, names.first()) }
        val title = value("title", "text", "name") ?: error("This Nag link needs a title")
        val previous = existing.firstOrNull {
            it.source != null && it.externalId != null && it.source == value("source") &&
                it.externalId == value("id", "externalid", "external_id")
        }
        val anchor = value("at", "start", "date")?.let { startTime(it, now, zone) }
            ?: value("in")?.let { addExact(now, delayMillis(it)) }
            ?: previous?.schedule?.anchor ?: now
        val times = value("times", "time")
        val days = value("days")
        val repeat = when (value("repeat")?.lowercase()) {
            null -> if (times != null || days != null) Repeat.Custom else previous?.schedule?.repeat ?: Repeat.Once
            "once", "never", "none" -> Repeat.Once
            "daily", "day", "everyday" -> Repeat.Daily
            "weekdays", "weekday" -> Repeat.Weekdays
            "weekly", "week" -> Repeat.Weekly
            "monthly", "month" -> Repeat.Monthly
            "every_days" -> Repeat.EveryDays
            "custom" -> Repeat.Custom
            else -> error("Unknown repeat rule")
        }
        val local = Instant.fromEpochMilliseconds(anchor).toLocalDateTime(zone)
        val slots = if (times == null && days == null) previous?.schedule?.slots.orEmpty() else {
            val weekdays = days?.let(::parseDays) ?: (1..7).toSet()
            val minutes = times?.split(',')?.map(::minuteOfDay) ?: listOf(local.hour * 60 + local.minute)
            minutes.map { Slot(it, weekdays) }
        }
        require(repeat != Repeat.Custom || slots.isNotEmpty()) { "Custom repeats need at least one time" }
        val schedule = Schedule(anchor, repeat,
            int(NagLimits.INTERVAL_DAYS, "every_days") ?: previous?.schedule?.intervalDays ?: 1,
            int(NagLimits.MONTH_DAY, "month_day") ?: previous?.schedule?.monthDay ?: local.day, slots)
        val escalation = value("escalation")?.let { raw ->
            Escalation.entries.firstOrNull { it.name.equals(raw, ignoreCase = true) } ?: error("Unknown escalation")
        }
        val limit = value("snoozes")
        return (previous ?: Nag(newId(), title, schedule)).copy(
            title = title,
            notes = values["notes"] ?: previous?.notes.orEmpty(),
            schedule = schedule,
            interval = int(NagLimits.MINUTES, "every", "interval") ?: previous?.interval ?: 15,
            escalation = escalation ?: previous?.escalation ?: Escalation.Steady,
            snoozeMinutes = int(NagLimits.MINUTES, "snooze") ?: previous?.snoozeMinutes ?: 10,
            snoozeLimit = when (limit?.lowercase()) {
                null -> previous?.snoozeLimit
                "unlimited", "none", "any" -> null
                else -> number(limit, NagLimits.SNOOZE_LIMIT, "Snooze limit")
            },
            source = value("source"),
            externalId = value("id", "externalid", "external_id"),
            link = value("link", "url")?.also { require(scheme(it) != null) } ?: previous?.link,
        )
    }

    /** The scheme of a URI reference, found the way Android's `Uri.getScheme` finds it. */
    fun scheme(uri: String): String? {
        for ((index, char) in uri.withIndex()) {
            when (char) {
                ':' -> return uri.substring(0, index)
                '/', '?', '#' -> return null
            }
        }
        return null
    }

    /** Percent-encodes [value] as UTF-8, leaving letters, digits and `_-!.~'()*` unencoded. */
    fun encode(value: String): String = buildString {
        for (byte in value.encodeToByteArray()) {
            val code = byte.toInt() and 0xff
            val char = code.toChar()
            if (code < 0x80 && (char.isLetterOrDigit() || char in "_-!.~'()*")) append(char)
            else append('%').append(HEX[code shr 4]).append(HEX[code and 0xf])
        }
    }

    private const val HEX = "0123456789ABCDEF"
}

/** Parses `HH:mm` or `HHmm`. */
fun minuteOfDay(text: String): Int {
    val match = Regex("(\\d{1,2}):(\\d{2})|(\\d{2})(\\d{2})").matchEntire(text.trim())
    require(match != null) { "Enter a time as HH:mm" }
    val hour = (match.groups[1] ?: match.groups[3])!!.value.toInt()
    val minute = (match.groups[2] ?: match.groups[4])!!.value.toInt()
    require(hour in 0..23 && minute in 0..59) { "Enter a valid time" }
    return hour * 60 + minute
}

/** A minute of the day as `HH:mm`. */
fun timeText(minute: Int) = "${(minute / 60).toString().padStart(2, '0')}:${(minute % 60).toString().padStart(2, '0')}"

/** [time] as local `yyyy-MM-dd HH:mm` in [zone]. */
fun localTime(time: Long, zone: TimeZone): String {
    val local = Instant.fromEpochMilliseconds(time).toLocalDateTime(zone)
    return "${local.date} ${timeText(local.hour * 60 + local.minute)}"
}

/** An ISO 8601 date-time with an offset where seconds are optional, as `java.time` reads it. */
private val OFFSET_DATE_TIME = DateTimeComponents.Format {
    date(LocalDate.Formats.ISO)
    char('T')
    hour(); char(':'); minute()
    optional {
        char(':'); second()
        optional { char('.'); secondFraction(1, 9) }
    }
    offset(UtcOffset.Formats.ISO)
}

/**
 * Reads an instant, a local date-time, a date (09:00) or a time of day. A time of day means its next
 * occurrence, allowing up to a minute in the past.
 */
fun startTime(text: String, now: Long, zone: TimeZone): Long {
    val input = text.trim()
    runCatching { return Instant.parse(input).toEpochMilliseconds() }
    runCatching { return OFFSET_DATE_TIME.parse(input).toInstantUsingOffset().toEpochMilliseconds() }
    runCatching { return LocalDateTime.parse(input.replace(' ', 'T')).toInstant(zone).toEpochMilliseconds() }
    runCatching { return LocalDate.parse(input).atTime(9, 0).toInstant(zone).toEpochMilliseconds() }
    val minute = minuteOfDay(input)
    val today = Instant.fromEpochMilliseconds(now).toLocalDateTime(zone).date
    val candidate = localAt(today, minute, zone)
    return if (candidate > now - 60_000L) candidate else localAt(today.plus(1, DateTimeUnit.DAY), minute, zone)
}

/** Reads weekday names and groups (`mon,wed`, `weekdays`, `weekends`, `daily`) as ISO day numbers. */
fun parseDays(raw: String): Set<Int> = raw.split(',').flatMap { token ->
    when (val day = token.trim().lowercase()) {
        "daily", "everyday", "all" -> (1..7).toList()
        "weekdays" -> (1..5).toList()
        "weekends" -> listOf(6, 7)
        else -> listOf((WEEKDAY_NAMES.indexOfFirst { it.lowercase() == day.take(3) } + 1).also {
            require(it > 0) { "Unknown weekday: ${token.trim()}" }
        })
    }
}.toSet()

/** ISO day numbers as the comma-separated weekday codes links use, for example `Mon,Wed`. */
fun weekdayCodes(days: Set<Int>): String = days.sorted().joinToString(",") { WEEKDAY_NAMES[it - 1] }

/** Parses a whole number in [range], or throws with a message naming [label]. */
fun number(raw: String, range: IntRange, label: String): Int {
    val value = raw.toIntOrNull()
    require(value != null && value in range) { "$label must be between ${range.first} and ${range.last}" }
    return value
}

/** Reads a delay as minutes (`90`) or units (`1h30m`, `2d`, `45s`). */
fun delayMillis(raw: String): Long {
    val input = raw.lowercase().filterNot(Char::isWhitespace)
    input.toLongOrNull()?.let {
        require(it >= 0) { "Delay must be positive" }
        return multiplyExact(it, 60_000)
    }
    val parts = Regex("(\\d+)([smhd])").findAll(input).toList()
    require(parts.isNotEmpty() && parts.joinToString("") { it.value } == input) { "Invalid reminder delay" }
    return parts.fold(0L) { total, part ->
        val factor = when (part.groupValues[2]) {
            "d" -> 86_400_000L
            "h" -> 3_600_000L
            "m" -> 60_000L
            else -> 1_000L
        }
        addExact(total, multiplyExact(part.groupValues[1].toLong(), factor))
    }
}

private fun addExact(a: Long, b: Long): Long {
    val sum = a + b
    if ((a xor sum) and (b xor sum) < 0) throw ArithmeticException("long overflow")
    return sum
}

private fun multiplyExact(a: Long, b: Long): Long {
    val product = a * b
    if (a != 0L && (product / a != b || (a == -1L && b == Long.MIN_VALUE))) throw ArithmeticException("long overflow")
    return product
}
