package com.greenmiststudios.nag.rules

import kotlinx.serialization.Serializable

/**
 * Snooze state of a nag's current occurrence. Times are epoch milliseconds. This is a boundary type:
 * each platform maps its own stored model to it and back, so adopting it needs no storage migration.
 */
@Serializable
data class SnoozeState(
    val startAt: Long,
    val finished: Boolean = false,
    val archived: Boolean = false,
    /** Null allows unlimited snoozes. */
    val maxSnoozes: Int? = 3,
    val snoozeCount: Int = 0,
    val snoozedUntil: Long? = null,
)

object SnoozeRules {
    const val MAX_SNOOZE_MINUTES = 1440

    /** The current occurrence has started and isn't done. Snoozed nags are still outstanding. */
    fun isOutstanding(state: SnoozeState, now: Long): Boolean =
        !state.archived && !state.finished && state.startAt <= now

    fun snoozesLeft(state: SnoozeState): Int? = state.maxSnoozes?.let { maxOf(0, it - state.snoozeCount) }

    /** Snoozing while already snoozed is allowed and restarts the snooze from [now]. */
    fun canSnooze(state: SnoozeState, now: Long): Boolean =
        isOutstanding(state, now) && (snoozesLeft(state) ?: 1) > 0

    /** The state after snoozing for [minutes], or null when [canSnooze] is false. */
    @Throws(IllegalArgumentException::class)
    fun snooze(state: SnoozeState, now: Long, minutes: Int): SnoozeState? {
        require(minutes in 1..MAX_SNOOZE_MINUTES) { "Snooze minutes must be 1 to $MAX_SNOOZE_MINUTES, not $minutes" }
        if (!canSnooze(state, now)) return null
        return state.copy(snoozeCount = state.snoozeCount + 1, snoozedUntil = now + minutes * 60_000L)
    }

    /** Completing an occurrence resets its snoozes. */
    fun completed(state: SnoozeState): SnoozeState = state.copy(snoozeCount = 0, snoozedUntil = null)
}
