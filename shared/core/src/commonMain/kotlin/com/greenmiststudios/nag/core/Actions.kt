package com.greenmiststudios.nag.core

import kotlinx.datetime.*
import kotlin.time.Instant

/** Packs a custom time's minute and weekdays into one integer: the minute times [SIZE] plus a 7-bit day mask. */
object DayMask {
    const val SIZE = 1 shl 7

    /** A bit per ISO weekday, Monday in bit 0. */
    fun of(days: Set<Int>) = days.sumOf { 1 shl (it - 1) }

    /** The ISO weekdays set in the low seven bits of [value]. */
    fun days(value: Int) = (1..7).filter { value and (1 shl (it - 1)) != 0 }.toSet()

    fun slot(minute: Int, days: Set<Int>) = minute * SIZE + of(days)
    fun slot(slot: Slot) = slot(slot.minute, slot.days)
    fun minute(value: Int) = value / SIZE
    fun toSlot(value: Int) = Slot(minute(value), days(value))
}

/** The custom slot a windowed nag stores: the window's start on its weekdays. */
val NagWindow.slot: Slot get() = Slot(startMinute, weekdays)

/**
 * The schedule after an edit. Fields that don't apply to [repeat] keep their previous values. A monthly
 * repeat without a day uses the anchor's day of the month in [zone].
 */
fun Schedule.edited(
    anchor: Long,
    repeat: Repeat,
    zone: TimeZone,
    intervalDays: Int? = null,
    monthDay: Int? = null,
    slots: List<Slot>? = null,
) = Schedule(anchor, repeat,
    if (repeat == Repeat.EveryDays) intervalDays ?: this.intervalDays else this.intervalDays,
    if (repeat == Repeat.Monthly) monthDay ?: Instant.fromEpochMilliseconds(anchor).toLocalDateTime(zone).day
        else this.monthDay,
    slots ?: this.slots)

/**
 * The first time after [now], within a week, that a new daily, weekday or weekly nag at [minute] fires.
 * [weekday] is the ISO day for weekly repeats.
 */
fun firstAnchor(repeat: Repeat, weekday: Int, minute: Int, now: Long, zone: TimeZone): Long {
    val today = Instant.fromEpochMilliseconds(now).toLocalDateTime(zone).date
    return (0..7).asSequence().map { today.plus(it, DateTimeUnit.DAY) }
        .filter {
            when (repeat) {
                Repeat.Weekly -> it.dayOfWeek.isoDayNumber == weekday
                Repeat.Weekdays -> it.dayOfWeek.isoDayNumber <= 5
                else -> true
            }
        }
        .map { localAt(it, minute, zone) }
        .first { it > now }
}

/** An edit to a list from the list editor: new tags to create and the nag to create, link or unlink. */
data class ListEdit(val list: TaskList, val newTags: List<ListTag>, val newNag: Nag?, val linkNag: String?)

fun NagState.updateNag(id: String, transform: (Nag) -> Nag) =
    copy(nags = nags.map { if (it.id == id) transform(it) else it })

fun NagState.delete(id: String) = copy(nags = nags.filterNot { it.id == id })

/** Removes finished one-off nags; archived nags stay. */
fun NagState.clearDone() = copy(nags = nags.filterNot { it.completed && !it.archived })

/** Undoes a completion that turned [before] into [after], unless the nag changed again since. */
fun NagState.undoCompletion(before: Nag, after: Nag) =
    updateNag(before.id) { if (it.revision == after.revision) before.copy(revision = it.revision + 1) else it }

fun NagState.save(edit: ListEdit, now: Long, zone: TimeZone): NagState {
    val list = list(edit.list.id)?.rename(edit.list.title, now)?.withTags(edit.list.tagIds, now)?.let {
        if (it.stopNagWhenDone == edit.list.stopNagWhenDone) it
        else it.copy(stopNagWhenDone = edit.list.stopNagWhenDone, updatedAt = now)
    } ?: edit.list
    val state = edit.newTags.fold(this) { state, tag -> state.saveTag(tag) }.saveList(list)
    return when {
        edit.newNag != null -> state.save(edit.newNag, now, zone).link(edit.newNag.id, list.id)
        edit.linkNag != null -> state.link(edit.linkNag, list.id)
        else -> state.unlink(list.id)
    }
}

/** The earliest reminder across all nags, or null when nothing is scheduled. */
fun NagState.nextReminder(now: Long, zone: TimeZone) = nags.mapNotNull { reminder(it, now, zone) }.minOrNull()

/** Marks every nag whose reminder is due as alerted. Returns the new state and the nags to notify about. */
fun NagState.deliver(now: Long, zone: TimeZone): Pair<NagState, List<Nag>> {
    val delivered = mutableListOf<Nag>()
    val next = copy(nags = nags.map { nag ->
        val reminder = reminder(nag, now, zone)
        if (reminder != null && reminder <= now) nag.copy(lastAlert = reminder).also(delivered::add) else nag
    })
    return next to delivered
}

/** Nags whose notification must go: deleted, changed since it was shown, moved list, or paused by its list. */
fun NagState.staleNotifications(after: NagState): Set<String> {
    val previous = nags.associateBy { it.id }
    val retained = after.nags.map { it.id }.toSet()
    return nags.filterNot { it.id in retained }.map { it.id }.toSet() + after.nags.filter {
        previous[it.id]?.let { p -> p.revision != it.revision || p.listId != it.listId } == true || after.suppressed(it)
    }.map { it.id }
}

/** A button on a reminder notification. */
sealed interface NotificationAction {
    data object OpenList : NotificationAction
    data class Tick(val task: TaskItem) : NotificationAction
    data object Done : NotificationAction
    data object Snooze : NotificationAction
    data object Start : NotificationAction
}

fun notificationActions(nag: Nag, list: TaskList?, now: Long): List<NotificationAction> = buildList {
    if (list != null) {
        add(NotificationAction.OpenList)
        list.open.firstOrNull()?.let { add(NotificationAction.Tick(it)) }
        if (nag.canSnooze(now)) add(NotificationAction.Snooze)
    } else {
        add(NotificationAction.Done)
        if (nag.canSnooze(now)) add(NotificationAction.Snooze)
        if (nag.canStart(now)) add(NotificationAction.Start)
    }
}

/** A notification action as delivered back to the app, named by [command]. */
enum class ReminderCommand(val command: String) {
    Done("done"), Start("start"), Snooze("snooze"), Tick("tick");

    companion object {
        fun of(command: String?) = entries.firstOrNull { it.command == command }
    }
}

/**
 * Applies a notification action. [param] reads the action link's query (see [NagLink.action]). The action is
 * ignored unless the nag still has the revision and last alert the notification was shown with.
 */
fun NagState.handle(command: ReminderCommand, param: (String) -> String?, now: Long, zone: TimeZone): NagState {
    val target = nags.firstOrNull { nag -> nag.id == param("id") &&
        nag.revision.toString() == param("revision") && nag.lastAlert.toString() == param("alert") } ?: return this
    return when (command) {
        ReminderCommand.Tick -> {
            val listId = param("list")
            val itemId = param("item")
            if (listId == null || itemId == null || target.listId != listId) this else completeTask(listId, itemId, now)
        }
        ReminderCommand.Done -> updateNag(target.id) { it.complete(now, zone) }
        ReminderCommand.Start -> updateNag(target.id) { it.start(now) }
        ReminderCommand.Snooze -> updateNag(target.id) { it.snooze(now) }
    }
}
