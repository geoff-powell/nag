package com.greenmiststudios.nag.core

import kotlinx.datetime.*
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlin.math.pow
import kotlin.time.Instant

@Serializable
enum class Repeat { Once, Daily, Weekdays, Weekly, Custom, EveryDays, Monthly }

@Serializable
enum class Escalation { Steady, Gentle, Relentless }

@Serializable
data class Slot(val minute: Int, val days: Set<Int> = (1..7).toSet())

@Serializable
data class Schedule(
    val anchor: Long,
    val repeat: Repeat = Repeat.Once,
    val intervalDays: Int = 1,
    val monthDay: Int = 1,
    val slots: List<Slot> = emptyList(),
) {
    fun next(after: Long, zone: TimeZone): Long? {
        if (repeat == Repeat.Once) return null
        val start = Instant.fromEpochMilliseconds(anchor).toLocalDateTime(zone)
        val current = Instant.fromEpochMilliseconds(after).toLocalDateTime(zone)
        fun at(day: LocalDate, minute: Int) = day.atTime(minute / 60, minute % 60)
            .toInstant(zone).toEpochMilliseconds()
        val minute = start.hour * 60 + start.minute
        return when (repeat) {
            Repeat.EveryDays -> {
                val elapsed = start.date.daysUntil(current.date).coerceAtLeast(0)
                val offset = elapsed / intervalDays * intervalDays
                val day = start.date.plus(offset, DateTimeUnit.DAY)
                at(day, minute).takeIf { it > after }
                    ?: at(day.plus(intervalDays, DateTimeUnit.DAY), minute)
            }
            Repeat.Monthly -> {
                val month = LocalDate(current.year, current.month, 1)
                (0..1).firstNotNullOfOrNull { offset ->
                    val first = month.plus(offset, DateTimeUnit.MONTH)
                    val next = first.plus(1, DateTimeUnit.MONTH)
                    val day = minOf(monthDay, first.daysUntil(next))
                    at(first.plus(day - 1, DateTimeUnit.DAY), minute).takeIf { it > after }
                }
            }
            else -> (0..7).firstNotNullOfOrNull { offset ->
                val day = current.date.plus(offset, DateTimeUnit.DAY)
                val weekday = day.dayOfWeek.isoDayNumber
                val candidates = when (repeat) {
                    Repeat.Custom -> slots.filter { weekday in it.days }.map { it.minute }
                    Repeat.Weekdays -> listOf(minute).filter { weekday <= 5 }
                    Repeat.Weekly -> listOf(minute).filter { day.dayOfWeek == start.dayOfWeek }
                    else -> listOf(minute)
                }
                candidates.map { at(day, it) }.filter { it > after }.minOrNull()
            }
        }
    }
}

@Serializable
data class QuietHours(val start: Int, val end: Int) {
    fun defer(time: Long, zone: TimeZone): Long {
        if (start == end) return time
        val today = Instant.fromEpochMilliseconds(time).toLocalDateTime(zone).date
        fun at(day: LocalDate, minute: Int) = day.atTime(minute / 60, minute % 60)
            .toInstant(zone).toEpochMilliseconds()
        val starts = if (start > end) listOf(today, today.minus(1, DateTimeUnit.DAY)) else listOf(today)
        return starts.firstNotNullOfOrNull { day ->
            val endDay = if (start > end) day.plus(1, DateTimeUnit.DAY) else day
            val endAt = at(endDay, end)
            endAt.takeIf { time >= at(day, start) && time < endAt }
        } ?: time
    }
}

@Serializable
data class Nag(
    val id: String,
    val title: String,
    val schedule: Schedule,
    val due: Long = schedule.anchor,
    val notes: String = "",
    val interval: Int = 15,
    val escalation: Escalation = Escalation.Steady,
    val snoozeMinutes: Int = 10,
    val snoozeLimit: Int? = null,
    val workMinutes: Int = 25,
    val source: String? = null,
    val externalId: String? = null,
    val link: String? = null,
    val completed: Boolean = false,
    val started: Long? = null,
    val snoozed: Long? = null,
    val snoozes: Int = 0,
    val lastAlert: Long? = null,
    val revision: Long = 0,
    val archived: Boolean = false,
    val lastCompleted: Long? = null,
    val listId: String? = null,
    val window: NagWindow? = null,
) {
    fun canStart(now: Long) = !archived && !completed && due <= now && started == null
    fun canSnooze(now: Long) = !archived && !completed && due <= now && (snoozeLimit == null || snoozes < snoozeLimit)

    fun canComplete(now: Long, zone: TimeZone): Boolean {
        val tomorrow = Instant.fromEpochMilliseconds(now).toLocalDateTime(zone).date
            .plus(1, DateTimeUnit.DAY).atStartOfDayIn(zone).toEpochMilliseconds()
        return !archived && !completed && (schedule.repeat == Repeat.Once || due < tomorrow)
    }

    fun wasCompleted(now: Long, zone: TimeZone): Boolean {
        val done = lastCompleted ?: return false
        return Instant.fromEpochMilliseconds(done).toLocalDateTime(zone).date ==
            Instant.fromEpochMilliseconds(now).toLocalDateTime(zone).date
    }

    /** Completed today; the next time window is still ahead. */
    fun isDoneTodayAwaitingNextWindow(now: Long, zone: TimeZone) =
        window != null && !archived && !completed && wasCompleted(now, zone) && due > now

    /** The list check looks finished: a one-off that's done, or a repeating nag completed today. */
    fun showsFinishedCheck(now: Long, zone: TimeZone) =
        completed || (wasCompleted(now, zone) && !canComplete(now, zone) && !isDoneTodayAwaitingNextWindow(now, zone))

    fun complete(now: Long, zone: TimeZone): Nag {
        if (!canComplete(now, zone)) return this
        val next = window?.nextStart(maxOf(now, due), zone) ?: schedule.next(maxOf(now, due), zone)
        return copy(due = next ?: due, completed = next == null, lastCompleted = now, started = null, snoozed = null,
            snoozes = 0, lastAlert = null, revision = revision + 1)
    }

    fun start(now: Long) = if (canStart(now)) copy(started = now, lastAlert = null,
        revision = revision + 1) else this

    /** Ticking off a linked task restarts the work period, even when already started. */
    fun markStarted(now: Long) = if (!archived && !completed && due <= now) copy(started = now, lastAlert = null,
        revision = revision + 1) else this

    /** Due now; a windowed nag only nags inside a window instance. */
    fun nagging(now: Long, zone: TimeZone): Boolean {
        if (archived || completed || due > now) return false
        val window = window ?: return true
        return window.instances(maxOf(due, now), zone).firstOrNull()?.let { it.start <= now } == true
    }

    fun snooze(now: Long, minutes: Int = snoozeMinutes) = if (canSnooze(now)) copy(snoozed = now + minutes * 60_000L,
        snoozes = snoozes + 1, lastAlert = null, revision = revision + 1) else this

    fun reopen() = if (completed && !archived) copy(completed = false, lastCompleted = null,
        lastAlert = null, revision = revision + 1) else this

    fun archive(value: Boolean) = copy(archived = value, lastAlert = null, revision = revision + 1)

    fun reminder(now: Long, quiet: QuietHours?, zone: TimeZone): Long? {
        if (completed || archived) return null
        window?.let { return windowReminder(it, now, quiet, zone) }
        val workEnd = started?.plus(workMinutes * 60_000L) ?: due
        val nagStart = maxOf(due, snoozed ?: due, workEnd)
        val overdue = ((lastAlert ?: nagStart) - nagStart).coerceAtLeast(0)
        val next = maxOf(nagStart, lastAlert?.plus(delay(overdue, interval)) ?: nagStart)
        val candidate = maxOf(next, now)
        return quiet?.defer(candidate, zone) ?: candidate
    }

    // Escalation inside a window is measured from the instance start; fires past the instance end are dropped.
    private fun windowReminder(window: NagWindow, now: Long, quiet: QuietHours?, zone: TimeZone): Long? {
        val resume = maxOf(snoozed ?: 0L, started?.plus(workMinutes * 60_000L) ?: 0L)
        return window.instances(maxOf(due, now), zone).firstNotNullOfOrNull { instance ->
            val first = maxOf(instance.start, resume)
            val alert = lastAlert?.takeIf { it >= instance.start }
            val next = if (alert == null) first
                else maxOf(first, alert + delay(alert - instance.start, window.intervalMinutes))
            val candidate = maxOf(next, now).let { quiet?.defer(it, zone) ?: it }
            candidate.takeIf { it <= instance.end }
        }
    }


    private fun delay(overdue: Long, minutes: Int): Long {
        val base = minutes * 60_000L
        return when (escalation) {
            Escalation.Steady -> base
            Escalation.Gentle -> maxOf(60_000L, base / 2, (base * 0.75.pow((overdue / 3_600_000L).toDouble())).toLong())
            Escalation.Relentless -> maxOf(60_000L, (base * 0.5.pow((overdue / 1_800_000L).toDouble())).toLong())
        }
    }
}

@Serializable
data class NagState(
    val nags: List<Nag> = emptyList(),
    val quiet: QuietHours? = null,
    val lists: List<TaskList> = emptyList(),
    val tags: List<ListTag> = emptyList(),
) {
    fun groups(now: Long, zone: TimeZone): NagGroups {
        fun date(time: Long) = Instant.fromEpochMilliseconds(time).toLocalDateTime(zone).date
        val today = date(now)
        val open = nags.filterNot { it.archived }
        val (due, future) = open.partition { !it.completed && it.due <= now }
        val (done, upcoming) = future.partition { it.completed || it.lastCompleted?.let(::date) == today }
        val (later, distant) = upcoming.partition { it.due - now <= FUTURE_HORIZON }
        return NagGroups(due.sortedBy { it.due }, later.sortedBy { it.due }, distant.sortedBy { it.due },
            done.sortedByDescending { it.lastCompleted }, nags.filter { it.archived })
    }

    fun save(nag: Nag, now: Long, zone: TimeZone): NagState {
        val previous = nags.firstOrNull { it.id == nag.id }
        val basis = if (previous == null || previous.schedule != nag.schedule || previous.window != nag.window) {
            val window = nag.window
            val due = if (window != null) {
                window.instances(now, zone).firstOrNull()?.start ?: nag.schedule.anchor
            } else if (nag.schedule.repeat == Repeat.Custom) {
                nag.schedule.next(now, zone) ?: nag.schedule.anchor
            } else nag.schedule.anchor
            nag.copy(due = due, completed = false, started = null, snoozed = null,
                snoozes = 0, lastAlert = null)
        } else {
            nag.copy(due = previous.due, completed = previous.completed, started = previous.started,
                snoozed = previous.snoozed, snoozes = previous.snoozes, lastAlert = previous.lastAlert)
        }
        val saved = basis.copy(revision = (previous?.revision ?: 0L) + 1,
            archived = previous?.archived ?: false, lastCompleted = previous?.lastCompleted)
        return copy(nags = if (previous == null) nags + saved else nags.map {
            if (it.id == nag.id) saved else it
        })
    }

    fun list(id: String?) = lists.firstOrNull { it.id == id }
    fun listFor(nag: Nag) = nag.listId?.let(::list)
    fun nagFor(listId: String) = nags.firstOrNull { it.listId == listId }

    /** A nag linked to a complete list that stops when done schedules nothing and is never due. */
    fun suppressed(nag: Nag) = listFor(nag)?.let { it.stopNagWhenDone && it.complete } == true
    fun reminder(nag: Nag, now: Long, zone: TimeZone) = if (suppressed(nag)) null else nag.reminder(now, quiet, zone)
    fun nagging(nag: Nag, now: Long, zone: TimeZone) = !suppressed(nag) && nag.nagging(now, zone)

    fun filter(tagId: String?) = if (tagId == null) lists else lists.filter { tagId in it.tagIds }

    fun saveList(list: TaskList) = copy(lists = if (lists.none { it.id == list.id }) lists + list
        else lists.map { if (it.id == list.id) list else it })

    fun deleteList(id: String) = copy(lists = lists.filterNot { it.id == id },
        nags = nags.map { if (it.listId == id) it.copy(listId = null) else it })

    fun saveTag(tag: ListTag) = copy(tags = if (tags.none { it.id == tag.id }) tags + tag
        else tags.map { if (it.id == tag.id) tag else it })

    fun deleteTag(id: String, now: Long) = copy(tags = tags.filterNot { it.id == id },
        lists = lists.map { it.withTags(it.tagIds - id, now) })

    /** Links nag [nagId] to list [listId], unlinking any other nag that pointed at the list. */
    fun link(nagId: String, listId: String) = copy(nags = nags.map {
        when {
            it.id == nagId -> it.copy(listId = listId)
            it.listId == listId -> it.copy(listId = null)
            else -> it
        }
    })

    fun unlink(listId: String) = copy(nags = nags.map { if (it.listId == listId) it.copy(listId = null) else it })

    fun updateList(id: String, transform: (TaskList) -> TaskList) =
        copy(lists = lists.map { if (it.id == id) transform(it) else it })

    /** Completes a task and marks the linked nag started. */
    fun completeTask(listId: String, itemId: String, now: Long): NagState {
        val before = list(listId) ?: return this
        val after = before.complete(itemId, now)
        if (after == before) return this
        return updateList(listId) { after }
            .copy(nags = nags.map { if (it.listId == listId) it.markStarted(now) else it })
    }

    fun completeNext(listId: String, now: Long) =
        list(listId)?.open?.firstOrNull()?.let { completeTask(listId, it.id, now) } ?: this

    fun untickTask(listId: String, itemId: String, now: Long) = updateList(listId) { it.untick(itemId, now) }

    fun encode(): String = json.encodeToString(this)

    companion object {
        private val json = Json { ignoreUnknownKeys = true }
        fun decode(text: String): NagState = json.decodeFromString(text)
    }
}
data class NagGroups(
    val now: List<Nag>,
    val later: List<Nag>,
    val future: List<Nag>,
    val done: List<Nag>,
    val archived: List<Nag>,
)

const val FUTURE_HORIZON = 24 * 60 * 60_000L
