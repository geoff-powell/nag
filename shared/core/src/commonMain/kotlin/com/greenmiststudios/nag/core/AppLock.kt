package com.greenmiststudios.nag.core

/** Keeps a durable restoration list even if the process dies during a policy call. */
class AppLock(
    private val recorded: Set<String>,
    private val save: (Set<String>) -> Unit,
    private val apply: (packages: Set<String>, suspended: Boolean) -> Set<String>,
) {
    /**
     * Locks the selected apps that are installed and not already suspended. Returns the packages that
     * weren't locked: failures plus selected apps that were skipped.
     */
    fun engage(selection: Set<String>, available: Set<String>, isSuspended: (String) -> Boolean): Set<String> {
        val candidates = selection.intersect(available).filterNot(isSuspended).toSet()
        return engage(candidates) + (selection - candidates)
    }

    fun engage(packages: Set<String>): Set<String> {
        check(recorded.isEmpty()) { "Restore the current apps before starting another lock" }
        if (packages.isEmpty()) return emptySet()
        save(packages)
        val failures = apply(packages, true)
        save(packages - failures)
        return failures
    }

    fun release(): Set<String> {
        if (recorded.isEmpty()) return emptySet()
        val failures = apply(recorded, false)
        save(failures)
        return failures
    }
}

/** An app that can be locked: its package and launcher label. */
data class LockApp(val packageName: String, val label: String)

/** Launcher apps that can be locked: one entry per package, without [excluded] packages, sorted by label. */
fun lockableApps(apps: List<LockApp>, excluded: Set<String?>) = apps
    .filterNot { it.packageName in excluded }
    .distinctBy { it.packageName }
    .sortedBy { it.label.lowercase() }

/** The selection after checking or unchecking [packageName]. */
fun Set<String>.withSelection(packageName: String, checked: Boolean) =
    if (checked) this + packageName else this - packageName

/** A lock can be turned off while apps are recorded, or on when a selected app is available. */
fun canChangeLock(managed: Boolean, recorded: Set<String>, apps: List<LockApp>, selection: Set<String>) =
    managed && (recorded.isNotEmpty() || apps.any { it.packageName in selection })
