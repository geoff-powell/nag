package com.greenmiststudios.nag.core

import kotlinx.datetime.TimeZone

/** Nags due now, as the Nags due tile and shortcut count them. */
fun NagState.dueCount(now: Long, zone: TimeZone) = nags.count { nagging(it, now, zone) }

/** The oldest due nag that isn't snoozed or in a work period, shown in the ongoing overdue notification. */
fun NagState.overdueFocus(now: Long, zone: TimeZone): Nag? = nags
    .filter { nagging(it, now, zone) }
    .filterNot { nag -> nag.snoozed?.let { it > now } == true }
    .filterNot { nag -> nag.started?.let { it + nag.workMinutes * 60_000L > now } == true }
    .minByOrNull { it.due }

/** When a windowed nag stops being overdue: the end of its current window. Null for nags without a window. */
fun Nag.overdueEnds(now: Long, zone: TimeZone): Long? =
    window?.instances(now, zone)?.firstOrNull { it.start <= now }?.end

/** What tapping the Lock now tile does. The tile never turns a lock off. */
enum class LockTileTap { Engage, OpenLocks }

fun lockTileTap(managed: Boolean, recorded: Set<String>, apps: List<LockApp>, selection: Set<String>) =
    if (recorded.isEmpty() && canChangeLock(managed, recorded, apps, selection)) LockTileTap.Engage
    else LockTileTap.OpenLocks
