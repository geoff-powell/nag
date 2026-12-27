package com.greenmiststudios.nag.core

import kotlinx.datetime.TimeZone
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Instant

class TaskListTest {
    private val utc = TimeZone.UTC
    private val now = Instant.parse("2026-01-05T09:00:00Z").toEpochMilliseconds()
    private val list = TaskList("l", "Weekend chores", listOf("home"), createdAt = 0)
        .add("a", "Clean gutters", 1).add("b", "Mow lawn", 2).add("c", "Wash car", 3)

    @Test
    fun progressCountsDoneTasksAndEmptyListsAreNotComplete() {
        assertFalse(TaskList("e", "Empty").complete)
        assertEquals("0 of 3 done. Next: Clean gutters", list.progress)
        val done = list.complete("a", now).complete("b", now).complete("c", now)
        assertEquals(3, done.done)
        assertTrue(done.complete)
        assertEquals("3 of 3 done.", done.progress)
    }

    @Test
    fun doneIsNewestFirstAndUntickReturnsToListPosition() {
        val ticked = list.complete("b", now).complete("a", now + 1)
        assertEquals(listOf("c"), ticked.open.map { it.id })
        assertEquals(listOf("a", "b"), ticked.finished.map { it.id })
        assertEquals(now + 1, ticked.updatedAt)
        val reopened = ticked.untick("b", now + 2)
        assertEquals(listOf("b", "c"), reopened.open.map { it.id })
        assertNull(reopened.items.first { it.id == "b" }.completedAt)
        assertEquals(ticked, ticked.complete("a", now + 5))
        assertEquals(ticked, ticked.untick("c", now + 5))
    }

    @Test
    fun addingAppendsOpenAndDeletingRemoves() {
        val added = list.complete("a", now).add("d", "Sweep", now + 1)
        assertEquals(listOf("b", "c", "d"), added.open.map { it.id })
        assertFalse(added.items.last().done)
        assertEquals(now + 1, added.updatedAt)
        val deleted = added.delete("b", now + 2)
        assertEquals(listOf("a", "c", "d"), deleted.items.map { it.id })
        assertEquals(now + 2, deleted.updatedAt)
        assertEquals(deleted, deleted.delete("missing", now + 3))
    }

    @Test
    fun reorderingOpenTasksKeepsDoneSlots() {
        val ticked = list.complete("b", now)
        val moved = ticked.moveOpen(1, 0, now + 1)
        assertEquals(listOf("c", "b", "a"), moved.items.map { it.id })
        assertEquals(listOf("c", "a"), moved.open.map { it.id })
        assertEquals(now + 1, moved.updatedAt)
        assertEquals(ticked, ticked.moveOpen(0, 5, now))
    }

    @Test
    fun renamesAndTagsBumpUpdatedAt() {
        assertEquals(now, list.rename("Chores", now).updatedAt)
        val tagged = list.withTags(listOf("home", "work", "home"), now)
        assertEquals(listOf("home", "work"), tagged.tagIds)
        assertEquals(now, tagged.updatedAt)
        assertEquals(list, list.withTags(listOf("home"), now))
    }

    @Test
    fun tagColorsFallBackToGray() {
        assertEquals("teal", ListTag("t", "work", "teal").color)
        assertEquals("gray", ListTag("t", "work", "blue").color)
        assertFalse(listOf("orange", "indigo", "blue", "green").any { it in TAG_COLORS })
    }

    @Test
    fun linkingKeepsOneNagPerList() {
        val first = Nag("1", "First", Schedule(now), listId = "l")
        val second = Nag("2", "Second", Schedule(now), listId = "other")
        val state = NagState(listOf(first, second), lists = listOf(list)).link("2", "l")
        assertNull(state.nags[0].listId)
        assertEquals("l", state.nags[1].listId)
        assertEquals("2", state.nagFor("l")?.id)
        assertNull(state.unlink("l").nagFor("l"))
    }

    @Test
    fun deletingAListUnlinksItsNagAndDeletingATagKeepsLists() {
        val nag = Nag("1", "Chores", Schedule(now), listId = "l")
        val other = TaskList("m", "Trip", listOf("home", "travel"))
        val state = NagState(listOf(nag), lists = listOf(list, other),
            tags = listOf(ListTag("home", "home"), ListTag("travel", "travel")))
        val withoutList = state.deleteList("l")
        assertEquals(listOf("m"), withoutList.lists.map { it.id })
        assertEquals(listOf(nag.copy(listId = null)), withoutList.nags)
        val withoutTag = state.deleteTag("home", now)
        assertEquals(listOf("travel"), withoutTag.tags.map { it.id })
        assertEquals(listOf(emptyList(), listOf("travel")), withoutTag.lists.map { it.tagIds })
        assertEquals(listOf("l", "m"), state.filter("home").map { it.id })
        assertEquals(listOf("m"), state.filter("travel").map { it.id })
        assertEquals(2, state.filter(null).size)
    }

    @Test
    fun tickingATaskMarksTheLinkedNagStarted() {
        val due = Nag("1", "Chores", Schedule(now - 60_000L), listId = "l", lastAlert = now - 1)
        val state = NagState(listOf(due), lists = listOf(list)).completeTask("l", "a", now)
        val started = state.nags.single()
        assertEquals(now, started.started)
        assertNull(started.lastAlert)
        assertEquals(now + 25 * 60_000L, state.reminder(started, now, utc))
        val restarted = state.completeTask("l", "b", now + 60_000L).nags.single()
        assertEquals(now + 60_000L, restarted.started)
        val future = Nag("1", "Chores", Schedule(now + 60_000L), listId = "l")
        assertNull(NagState(listOf(future), lists = listOf(list)).completeTask("l", "a", now).nags.single().started)
        val next = NagState(listOf(due), lists = listOf(list)).completeNext("l", now)
        assertEquals(listOf("b", "c"), next.lists.single().open.map { it.id })
    }

    @Test
    fun completeListSuppressesTheNagUntilATaskReopens() {
        val nag = Nag("1", "Chores", Schedule(now), listId = "l")
        var state = NagState(listOf(nag), lists = listOf(list))
        listOf("a", "b", "c").forEach { state = state.completeTask("l", it, now) }
        val linked = state.nags.single()
        assertTrue(state.suppressed(linked))
        assertNull(state.reminder(linked, now, utc))
        assertFalse(state.nagging(linked, now, utc))
        assertFalse(state.updateList("l") { it.copy(stopNagWhenDone = false) }.suppressed(linked))
        val reopened = state.untickTask("l", "c", now)
        assertFalse(reopened.suppressed(linked))
        assertFalse(state.updateList("l") { it.add("d", "Sweep", now) }.suppressed(linked))
        assertFalse(NagState(listOf(nag), lists = listOf(TaskList("l", "Empty"))).suppressed(nag))
    }

    @Test
    fun serializationStaysBackwardCompatible() {
        val old = """{"nags":[{"id":"1","title":"Old","schedule":{"anchor":5}}],"quiet":{"start":1,"end":2}}"""
        val decoded = NagState.decode(old)
        assertNull(decoded.nags.single().listId)
        assertNull(decoded.nags.single().window)
        assertEquals(emptyList(), decoded.lists)
        val plain = NagState(listOf(Nag("1", "Old", Schedule(5)))).encode()
        assertFalse("lists" in plain || "listId" in plain || "window" in plain || "tags" in plain)
        assertEquals(decoded, NagState.decode(old.dropLast(1) + ""","future":true}"""))
        val full = NagState(listOf(Nag("1", "N", Schedule(5), listId = "l", window = NagWindow(60, 120))),
            lists = listOf(list), tags = listOf(ListTag("home", "home", "teal")))
        assertEquals(full, NagState.decode(full.encode()))
    }
}
