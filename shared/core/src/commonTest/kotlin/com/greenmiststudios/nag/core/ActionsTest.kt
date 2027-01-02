package com.greenmiststudios.nag.core

import kotlinx.datetime.TimeZone
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue
import kotlin.time.Instant

class ActionsTest {
    private val utc = TimeZone.UTC
    private fun at(text: String) = Instant.parse(text).toEpochMilliseconds()
    private val now = at("2026-01-15T12:00:00Z") // Thursday
    private val minute = 60_000L

    @Test
    fun packsDayMasks() {
        assertEquals(0b1000101, DayMask.of(setOf(1, 3, 7)))
        assertEquals(setOf(1, 3, 7), DayMask.days(0b1000101))
        val value = DayMask.slot(Slot(570, setOf(1, 5)))
        assertEquals(570 * 128 + 0b10001, value)
        assertEquals(570, DayMask.minute(value))
        assertEquals(Slot(570, setOf(1, 5)), DayMask.toSlot(value))
        assertEquals(Slot(540, setOf(6, 7)), NagWindow(540, 600, setOf(6, 7)).slot)
    }

    @Test
    fun editsKeepFieldsThatDontApply() {
        val previous = Schedule(0, Repeat.Daily, intervalDays = 4, monthDay = 9, slots = listOf(Slot(60)))
        val anchor = at("2026-01-31T23:30:00Z")
        assertEquals(Schedule(anchor, Repeat.Weekly, 4, 9, listOf(Slot(60))), previous.edited(anchor, Repeat.Weekly, utc))
        assertEquals(Schedule(anchor, Repeat.EveryDays, 2, 9, listOf(Slot(60))),
            previous.edited(anchor, Repeat.EveryDays, utc, intervalDays = 2, monthDay = 5))
        // A monthly repeat without a day uses the anchor's local day of the month.
        assertEquals(31, previous.edited(anchor, Repeat.Monthly, utc).monthDay)
        assertEquals(1, previous.edited(anchor, Repeat.Monthly, TimeZone.of("Europe/Paris")).monthDay)
        assertEquals(15, previous.edited(anchor, Repeat.Monthly, utc, monthDay = 15).monthDay)
        assertEquals(listOf(Slot(9)), previous.edited(anchor, Repeat.Custom, utc, slots = listOf(Slot(9))).slots)
    }

    @Test
    fun findsTheFirstAnchorForANewListNag() {
        assertEquals(at("2026-01-15T13:00:00Z"), firstAnchor(Repeat.Daily, 1, 13 * 60, now, utc))
        assertEquals(at("2026-01-16T09:00:00Z"), firstAnchor(Repeat.Daily, 1, 9 * 60, now, utc))
        assertEquals(at("2026-01-19T09:00:00Z"), firstAnchor(Repeat.Weekdays, 1, 9 * 60, now + 24 * 60 * minute, utc))
        assertEquals(at("2026-01-19T09:00:00Z"), firstAnchor(Repeat.Weekly, 1, 9 * 60, now, utc))
        assertEquals(at("2026-01-22T11:00:00Z"), firstAnchor(Repeat.Weekly, 4, 11 * 60, now, utc))
    }

    @Test
    fun editsNagsAndUndoesCompletions() {
        val a = Nag("a", "A", Schedule(now - minute))
        val done = Nag("b", "B", Schedule(now), completed = true)
        val archivedDone = Nag("c", "C", Schedule(now), completed = true, archived = true)
        val state = NagState(listOf(a, done, archivedDone))
        assertEquals(listOf(a, archivedDone), state.clearDone().nags)
        assertEquals(listOf(done, archivedDone), state.delete("a").nags)
        assertEquals("X", state.updateNag("a") { it.copy(title = "X") }.nags.first().title)

        val after = a.complete(now, utc)
        val completed = state.updateNag("a") { after }
        assertEquals(a.copy(revision = after.revision + 1), completed.undoCompletion(a, after).nags.first())
        val changed = completed.updateNag("a") { it.copy(revision = it.revision + 1) }
        assertSame(changed.nags.first(), changed.undoCompletion(a, after).nags.first())
    }

    @Test
    fun savesAListEdit() {
        val list = TaskList("l", "Chores", stopNagWhenDone = true)
        val other = Nag("other", "Other", Schedule(now), listId = "l")
        val state = NagState(listOf(other), lists = listOf(list))
        val tag = ListTag("t", "home")
        val newNag = Nag("new", "Chores", Schedule(now + minute, Repeat.Daily))
        val saved = state.save(ListEdit(list.copy(title = "Home chores", tagIds = listOf("t"), stopNagWhenDone = false),
            listOf(tag), newNag, null), now, utc)
        assertEquals(TaskList("l", "Home chores", listOf("t"), stopNagWhenDone = false, updatedAt = now),
            saved.list("l"))
        assertEquals(listOf(tag), saved.tags)
        assertEquals("l", saved.nags.single { it.id == "new" }.listId)
        assertNull(saved.nags.single { it.id == "other" }.listId)

        assertEquals("other", state.save(ListEdit(list, emptyList(), null, "other"), now, utc).nagFor("l")?.id)
        assertNull(state.save(ListEdit(list, emptyList(), null, null), now, utc).nagFor("l"))
        val added = NagState().save(ListEdit(TaskList("m", "New"), emptyList(), null, null), now, utc)
        assertEquals(listOf(TaskList("m", "New")), added.lists)
    }

    @Test
    fun picksTheNextReminderAndDeliversDueOnes() {
        val due = Nag("due", "Due", Schedule(now - minute))
        val later = Nag("later", "Later", Schedule(now + 10 * minute))
        val state = NagState(listOf(later, due, Nag("done", "Done", Schedule(now), completed = true)))
        assertEquals(now, state.nextReminder(now, utc))
        assertNull(NagState().nextReminder(now, utc))

        val (next, delivered) = state.deliver(now, utc)
        assertEquals(listOf(due.copy(lastAlert = now)), delivered)
        assertEquals(now, next.nags.single { it.id == "due" }.lastAlert)
        assertEquals(now + 10 * minute, next.nextReminder(now, utc))
        assertEquals(now + 15 * minute, next.reminder(next.nags.single { it.id == "due" }, now, utc))
    }

    @Test
    fun findsStaleNotifications() {
        val kept = Nag("kept", "K", Schedule(now))
        val edited = Nag("edited", "E", Schedule(now))
        val moved = Nag("moved", "M", Schedule(now))
        val paused = Nag("paused", "P", Schedule(now), listId = "done")
        val gone = Nag("gone", "G", Schedule(now))
        val before = NagState(listOf(kept, edited, moved, paused, gone))
        val after = NagState(listOf(kept, edited.copy(revision = 1), moved.copy(listId = "x"), paused),
            lists = listOf(TaskList("done", "Done", items = listOf(TaskItem("i", "I", completedAt = now)))))
        assertEquals(setOf("gone", "edited", "moved", "paused"), before.staleNotifications(after))
    }

    @Test
    fun choosesNotificationActions() {
        val nag = Nag("n", "N", Schedule(now - minute), snoozeLimit = 1)
        assertEquals(listOf(NotificationAction.Done, NotificationAction.Snooze, NotificationAction.Start),
            notificationActions(nag, null, now))
        assertEquals(listOf(NotificationAction.Done, NotificationAction.Start),
            notificationActions(nag.copy(snoozes = 1), null, now))
        val task = TaskItem("i", "Wash car")
        val list = TaskList("l", "L", items = listOf(TaskItem("d", "Done", completedAt = now), task))
        assertEquals(listOf(NotificationAction.OpenList, NotificationAction.Tick(task), NotificationAction.Snooze),
            notificationActions(nag, list, now))
        assertEquals(listOf(NotificationAction.OpenList), notificationActions(nag.copy(snoozes = 1),
            list.copy(items = emptyList()), now))
    }

    @Test
    fun handlesNotificationActionsOnlyForTheShownRevision() {
        val nag = Nag("n", "N", Schedule(now - minute), revision = 2, lastAlert = now - minute, listId = "l")
        val list = TaskList("l", "L", items = listOf(TaskItem("i", "I")))
        val state = NagState(listOf(nag), lists = listOf(list))
        fun params(vararg extra: Pair<String, String>) =
            mapOf("id" to "n", "revision" to "2", "alert" to (now - minute).toString()) + extra

        assertEquals(ReminderCommand.Snooze, ReminderCommand.of("snooze"))
        assertNull(ReminderCommand.of("com.greenmiststudios.nag.FIRE"))
        assertTrue(state.handle(ReminderCommand.Done, params()::get, now, utc).nags.single().completed)
        assertEquals(now, state.handle(ReminderCommand.Start, params()::get, now, utc).nags.single().started)
        assertEquals(1, state.handle(ReminderCommand.Snooze, params()::get, now, utc).nags.single().snoozes)
        val ticked = state.handle(ReminderCommand.Tick, params("list" to "l", "item" to "i")::get, now, utc)
        assertTrue(ticked.list("l")!!.complete)
        assertEquals(now, ticked.nags.single().started)

        assertSame(state, state.handle(ReminderCommand.Tick, params("list" to "x", "item" to "i")::get, now, utc))
        assertSame(state, state.handle(ReminderCommand.Tick, params()::get, now, utc))
        val stale = params() + ("revision" to "1")
        assertSame(state, state.handle(ReminderCommand.Done, stale::get, now, utc))
        val unalerted = NagState(listOf(nag.copy(lastAlert = null)))
        val nullAlert = params() + ("alert" to "null")
        assertTrue(unalerted.handle(ReminderCommand.Done, nullAlert::get, now, utc).nags.single().completed)
    }

    @Test
    fun choosesAppsToLock() {
        val apps = listOf(LockApp("b", "beta"), LockApp("nag", "Nag"), LockApp("a", "Alpha"), LockApp("b", "Beta 2"),
            LockApp("settings", "Settings"))
        assertEquals(listOf(LockApp("a", "Alpha"), LockApp("b", "beta")), lockableApps(apps, setOf("nag", "settings", null)))
        assertEquals(setOf("a", "b"), setOf("a").withSelection("b", true))
        assertEquals(setOf("a"), setOf("a", "b").withSelection("b", false))
        assertTrue(canChangeLock(true, emptySet(), listOf(LockApp("a", "A")), setOf("a")))
        assertTrue(canChangeLock(true, setOf("x"), emptyList(), emptySet()))
        assertFalse(canChangeLock(true, emptySet(), listOf(LockApp("a", "A")), setOf("b")))
        assertFalse(canChangeLock(false, setOf("x"), emptyList(), emptySet()))
    }

    @Test
    fun engagesOnlyAvailableUnsuspendedSelections() {
        var saved = emptySet<String>()
        val applied = mutableListOf<Set<String>>()
        val lock = AppLock(emptySet(), save = { saved = it }) { packages, _ -> applied += packages; setOf("c") }
        val skipped = lock.engage(setOf("a", "b", "c", "gone"), setOf("a", "b", "c")) { it == "b" }
        assertEquals(listOf(setOf("a", "c")), applied)
        assertEquals(setOf("a"), saved)
        assertEquals(setOf("c", "b", "gone"), skipped)
        assertFailsWith<IllegalStateException> {
            AppLock(setOf("a"), {}) { _, _ -> emptySet() }.engage(setOf("b"), setOf("b")) { false }
        }
    }
}
