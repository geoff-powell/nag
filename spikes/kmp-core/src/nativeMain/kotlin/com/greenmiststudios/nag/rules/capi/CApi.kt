@file:OptIn(ExperimentalForeignApi::class, ExperimentalNativeApi::class, ExperimentalObjCRefinement::class)

package com.greenmiststudios.nag.rules.capi

import com.greenmiststudios.nag.rules.Escalation
import com.greenmiststudios.nag.rules.EscalationRules
import com.greenmiststudios.nag.rules.JsonApi
import com.greenmiststudios.nag.rules.SnoozeRules
import com.greenmiststudios.nag.rules.SnoozeState
import kotlinx.cinterop.ByteVar
import kotlinx.cinterop.CPointer
import kotlinx.cinterop.DoubleVar
import kotlinx.cinterop.ExperimentalForeignApi
import kotlinx.cinterop.IntVar
import kotlinx.cinterop.LongVar
import kotlinx.cinterop.allocArray
import kotlinx.cinterop.nativeHeap
import kotlinx.cinterop.pointed
import kotlinx.cinterop.set
import kotlinx.cinterop.toKString
import kotlinx.cinterop.value
import kotlin.experimental.ExperimentalNativeApi
import kotlin.experimental.ExperimentalObjCRefinement
import kotlin.native.CName
import kotlin.native.HiddenFromObjC

// A flat C ABI for P/Invoke. Only numbers and UTF-8 strings cross it: no Kotlin objects, no bool (whose
// size differs between C and .NET marshalling), and no exceptions, which would abort the process.
// Every function returns a status code and writes results through out pointers.

const val NAG_OK = 0
const val NAG_NOT_ALLOWED = 1
const val NAG_INVALID_ARGUMENT = 2
const val NAG_INTERNAL_ERROR = 3

/** Passed for an absent time. */
const val NAG_NO_TIME = Long.MIN_VALUE

private inline fun guarded(block: () -> Int): Int = try {
    block()
} catch (_: IllegalArgumentException) {
    NAG_INVALID_ARGUMENT
} catch (_: Throwable) {
    NAG_INTERNAL_ERROR
}

private fun escalation(code: Int) = Escalation.entries.getOrNull(code)

/** `escalation`: 0 steady, 1 gentle, 2 relentless. */
@HiddenFromObjC
@CName("nag_escalation_interval")
fun escalationInterval(escalation: Int, baseSeconds: Double, overdueSeconds: Double, out: CPointer<DoubleVar>?): Int = guarded {
    val kind = escalation(escalation) ?: return NAG_INVALID_ARGUMENT
    out ?: return NAG_INVALID_ARGUMENT
    out.pointed.value = EscalationRules.intervalSeconds(kind, baseSeconds, overdueSeconds)
    NAG_OK
}

/** NAG_OK with the boundary in `out`, or NAG_NOT_ALLOWED when the interval never tightens. */
@HiddenFromObjC
@CName("nag_escalation_next_tightening")
fun escalationNextTightening(escalation: Int, baseSeconds: Double, overdueSeconds: Double, out: CPointer<DoubleVar>?): Int = guarded {
    val kind = escalation(escalation) ?: return NAG_INVALID_ARGUMENT
    out ?: return NAG_INVALID_ARGUMENT
    val boundary = EscalationRules.nextTighteningSeconds(kind, baseSeconds, overdueSeconds) ?: return NAG_NOT_ALLOWED
    out.pointed.value = boundary
    NAG_OK
}

/**
 * Snoozes for `minutes`. Times are epoch milliseconds or NAG_NO_TIME; flags are 0 or 1; a negative
 * `maxSnoozes` is unlimited. Returns NAG_NOT_ALLOWED, leaving the outputs untouched, when the nag
 * can't be snoozed.
 */
@HiddenFromObjC
@CName("nag_snooze")
fun snooze(
    startAt: Long,
    finished: Int,
    archived: Int,
    maxSnoozes: Int,
    snoozeCount: Int,
    snoozedUntil: Long,
    now: Long,
    minutes: Int,
    outSnoozeCount: CPointer<IntVar>?,
    outSnoozedUntil: CPointer<LongVar>?,
): Int = guarded {
    if (outSnoozeCount == null || outSnoozedUntil == null) return NAG_INVALID_ARGUMENT
    val state = SnoozeState(
        startAt = startAt,
        finished = finished != 0,
        archived = archived != 0,
        maxSnoozes = maxSnoozes.takeIf { it >= 0 },
        snoozeCount = snoozeCount,
        snoozedUntil = snoozedUntil.takeIf { it != NAG_NO_TIME },
    )
    val next = SnoozeRules.snooze(state, now, minutes) ?: return NAG_NOT_ALLOWED
    outSnoozeCount.pointed.value = next.snoozeCount
    outSnoozedUntil.pointed.value = next.snoozedUntil ?: NAG_NO_TIME
    NAG_OK
}

/** Completes an occurrence, resetting its snoozes. Inputs and conventions match nag_snooze. */
@HiddenFromObjC
@CName("nag_complete")
fun complete(
    startAt: Long,
    finished: Int,
    archived: Int,
    maxSnoozes: Int,
    snoozeCount: Int,
    snoozedUntil: Long,
    outSnoozeCount: CPointer<IntVar>?,
    outSnoozedUntil: CPointer<LongVar>?,
): Int = guarded {
    if (outSnoozeCount == null || outSnoozedUntil == null) return NAG_INVALID_ARGUMENT
    val state = SnoozeState(
        startAt = startAt,
        finished = finished != 0,
        archived = archived != 0,
        maxSnoozes = maxSnoozes.takeIf { it >= 0 },
        snoozeCount = snoozeCount,
        snoozedUntil = snoozedUntil.takeIf { it != NAG_NO_TIME },
    )
    val next = SnoozeRules.completed(state)
    outSnoozeCount.pointed.value = next.snoozeCount
    outSnoozedUntil.pointed.value = next.snoozedUntil ?: NAG_NO_TIME
    NAG_OK
}

/** Writes 1 to [out] when the nag can be snoozed, 0 when it can't, and returns a status code. */
@HiddenFromObjC
@CName("nag_can_snooze")
fun canSnooze(
    startAt: Long,
    finished: Int,
    archived: Int,
    maxSnoozes: Int,
    snoozeCount: Int,
    now: Long,
    out: CPointer<IntVar>?,
): Int = guarded {
    if (out == null) return NAG_INVALID_ARGUMENT
    val state = SnoozeState(startAt, finished != 0, archived != 0, maxSnoozes.takeIf { it >= 0 }, snoozeCount)
    out.pointed.value = if (SnoozeRules.canSnooze(state, now)) 1 else 0
    NAG_OK
}

/**
 * Takes and returns UTF-8 JSON (see JsonApi). The caller owns the returned string and must release it
 * with nag_free. Returns null if the request pointer is null or the library fails to produce a response.
 */
@HiddenFromObjC
@CName("nag_snooze_json")
fun snoozeJson(request: CPointer<ByteVar>?): CPointer<ByteVar>? {
    request ?: return null
    return try {
        val bytes = JsonApi.snooze(request.toKString()).encodeToByteArray()
        val result = nativeHeap.allocArray<ByteVar>(bytes.size + 1)
        bytes.forEachIndexed { index, byte -> result[index] = byte }
        result[bytes.size] = 0
        result
    } catch (e: Throwable) {
        null
    }
}

/** Releases a string returned by this library. Passing null does nothing. */
@HiddenFromObjC
@CName("nag_free")
fun free(pointer: CPointer<ByteVar>?) {
    pointer?.let { nativeHeap.free(it.rawValue) }
}
