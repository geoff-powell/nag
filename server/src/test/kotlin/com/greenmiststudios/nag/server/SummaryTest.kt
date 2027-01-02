package com.greenmiststudios.nag.server

import com.greenmiststudios.nag.core.Nag
import com.greenmiststudios.nag.core.NagState
import com.greenmiststudios.nag.core.Schedule
import kotlinx.datetime.TimeZone
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.time.Instant

class SummaryTest {
    private val now = Instant.parse("2026-01-15T12:00:00Z").toEpochMilliseconds()

    @Test
    fun summarizesAStateFileWithTheSharedRules() {
        val state = NagState(listOf(
            Nag("due", "Water plants", Schedule(now - 60_000)),
            Nag("later", "Call back", Schedule(now + 3_600_000)),
            Nag("old", "Filter", Schedule(now), archived = true),
        ))
        // Round-trip through the stored JSON format, as a server would read it.
        val decoded = NagState.decode(state.encode())
        assertEquals("Now: 1, coming up: 1, future: 0, done: 0, archived: 1\nNext reminder: 2026-01-15 07:00\n",
            summarize(decoded, now, TimeZone.of("America/New_York")))
        assertEquals("Now: 0, coming up: 0, future: 0, done: 0, archived: 0\nNext reminder: none\n",
            summarize(NagState(), now, TimeZone.UTC))
    }
}
