package com.greenmiststudios.nag.core

import kotlinx.datetime.TimeZone
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.time.Instant

class SurfacesTest {
    private val utc = TimeZone.UTC
    private val now = Instant.parse("2026-01-15T12:00:00Z").toEpochMilliseconds()
    private val minute = 60_000L
    private fun nag(id: String, due: Long) = Nag(id, id, Schedule(due))

    @Test
    fun countsNaggingNags() {
        val list = TaskList("list", "List", items = listOf(TaskItem("item", "Item", completedAt = now)))
        val state = NagState(nags = listOf(
            nag("due", now - minute),
            nag("snoozed", now - minute).copy(snoozed = now + 5 * minute),
            nag("started", now - minute).copy(started = now - minute),
            nag("future", now + minute),
            nag("completed", now - minute).copy(completed = true),
            nag("archived", now - minute).copy(archived = true),
            nag("suppressed", now - minute).copy(listId = "list"),
        ), lists = listOf(list))
        assertEquals(3, state.dueCount(now, utc))
        assertEquals(0, NagState().dueCount(now, utc))
    }

    @Test
    fun focusesTheOldestOverdueNag() {
        val newer = nag("newer", now - 5 * minute)
        val older = nag("older", now - 30 * minute)
        assertEquals("older", NagState(nags = listOf(newer, older)).overdueFocus(now, utc)?.id)

        val snoozed = older.copy(snoozed = now + 5 * minute)
        assertEquals("newer", NagState(nags = listOf(newer, snoozed)).overdueFocus(now, utc)?.id)
        val snoozeOver = older.copy(snoozed = now - minute)
        assertEquals("older", NagState(nags = listOf(newer, snoozeOver)).overdueFocus(now, utc)?.id)

        val working = older.copy(started = now - 10 * minute, workMinutes = 25)
        assertEquals("newer", NagState(nags = listOf(newer, working)).overdueFocus(now, utc)?.id)
        val workOver = older.copy(started = now - 30 * minute, workMinutes = 25)
        assertEquals("older", NagState(nags = listOf(newer, workOver)).overdueFocus(now, utc)?.id)

        assertNull(NagState(nags = listOf(nag("future", now + minute))).overdueFocus(now, utc))
        assertNull(NagState(nags = listOf(snoozed)).overdueFocus(now, utc))

        val list = TaskList("list", "List", items = listOf(TaskItem("item", "Item", completedAt = now)))
        assertNull(NagState(nags = listOf(older.copy(listId = "list")), lists = listOf(list)).overdueFocus(now, utc))
    }

    @Test
    fun overdueEndsWithTheWindow() {
        // 11:00–13:00 window; now is 12:00.
        val windowed = nag("windowed", now - 60 * minute).copy(window = NagWindow(11 * 60, 13 * 60))
        assertEquals(now + 60 * minute, windowed.overdueEnds(now, utc))
        assertNull(nag("plain", now - minute).overdueEnds(now, utc))
    }

    @Test
    fun lockTileOnlyEngages() {
        val apps = listOf(LockApp("a", "A"))
        assertEquals(LockTileTap.Engage, lockTileTap(true, emptySet(), apps, setOf("a")))
        assertEquals(LockTileTap.OpenLocks, lockTileTap(true, setOf("a"), apps, setOf("a")))
        assertEquals(LockTileTap.OpenLocks, lockTileTap(false, emptySet(), apps, setOf("a")))
        assertEquals(LockTileTap.OpenLocks, lockTileTap(true, emptySet(), apps, emptySet()))
        assertEquals(LockTileTap.OpenLocks, lockTileTap(true, emptySet(), apps, setOf("missing")))
    }
}
