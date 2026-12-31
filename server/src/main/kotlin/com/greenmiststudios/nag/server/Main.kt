package com.greenmiststudios.nag.server

import com.greenmiststudios.nag.core.NagState
import com.greenmiststudios.nag.core.localTime
import com.greenmiststudios.nag.core.nextReminder
import kotlinx.datetime.TimeZone
import java.io.File
import kotlin.time.Clock

/**
 * Placeholder for the Kotlin sync server (#85). Reads a Nag state file, or standard input, and prints a
 * summary using the shared rules.
 */
fun main(args: Array<String>) {
    val text = args.firstOrNull()?.let { File(it).readText() } ?: generateSequence(::readLine).joinToString("\n")
    print(summarize(NagState.decode(text), Clock.System.now().toEpochMilliseconds(), TimeZone.currentSystemDefault()))
}

fun summarize(state: NagState, now: Long, zone: TimeZone): String = buildString {
    val groups = state.groups(now, zone)
    appendLine("Now: ${groups.now.size}, coming up: ${groups.later.size}, future: ${groups.future.size}, " +
        "done: ${groups.done.size}, archived: ${groups.archived.size}")
    appendLine("Next reminder: ${state.nextReminder(now, zone)?.let { localTime(it, zone) } ?: "none"}")
}
