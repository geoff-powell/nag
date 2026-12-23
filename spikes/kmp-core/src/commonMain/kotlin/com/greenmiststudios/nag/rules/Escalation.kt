package com.greenmiststudios.nag.rules

import kotlin.math.floor
import kotlin.math.max
import kotlin.math.pow

/** How the nag interval tightens the longer a nag stays undone. Ported from Swift's NagCore. */
enum class Escalation(
    internal val stepSeconds: Double?,
    internal val factor: Double,
) {
    Steady(null, 1.0),
    Gentle(3600.0, 0.75),
    Relentless(1800.0, 0.5),
}

object EscalationRules {
    /** The shortest gap between nags, which is also the shortest repeating notification iOS allows. */
    const val MIN_INTERVAL_SECONDS = 60.0

    /** Seconds between nags once a nag has been overdue for [overdueSeconds]. */
    fun intervalSeconds(escalation: Escalation, baseSeconds: Double, overdueSeconds: Double): Double {
        val base = max(MIN_INTERVAL_SECONDS, baseSeconds)
        val step = escalation.stepSeconds ?: return base
        val steps = floor(max(0.0, overdueSeconds) / step)
        return maxOf(MIN_INTERVAL_SECONDS, floor(escalation, base), base * escalation.factor.pow(steps))
    }

    /** The overdue duration at which the interval next tightens, or null if it never will. */
    fun nextTighteningSeconds(escalation: Escalation, baseSeconds: Double, overdueSeconds: Double): Double? {
        val step = escalation.stepSeconds ?: return null
        val boundary = (floor(max(0.0, overdueSeconds) / step) + 1) * step
        val tighter = intervalSeconds(escalation, baseSeconds, boundary) < intervalSeconds(escalation, baseSeconds, overdueSeconds)
        return if (tighter) boundary else null
    }

    private fun floor(escalation: Escalation, base: Double) = when (escalation) {
        Escalation.Steady -> base
        Escalation.Gentle -> base / 2
        Escalation.Relentless -> MIN_INTERVAL_SECONDS
    }
}
