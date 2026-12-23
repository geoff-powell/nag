package com.greenmiststudios.nag.core

import kotlinx.serialization.Serializable

// Tag colors avoid the status colors (orange, indigo, blue, green).
val TAG_COLORS = listOf("red", "pink", "purple", "yellow", "brown", "teal", "gray")

@Serializable
data class ListTag(val id: String, val name: String, val colorName: String = "gray", val updatedAt: Long = 0) {
    val color: String get() = colorName.takeIf { it in TAG_COLORS } ?: "gray"
}

@Serializable
data class TaskItem(
    val id: String,
    val title: String,
    val completedAt: Long? = null,
    val createdAt: Long = 0,
    val updatedAt: Long = 0,
) {
    val done: Boolean get() = completedAt != null
}

@Serializable
data class TaskList(
    val id: String,
    val title: String,
    val tagIds: List<String> = emptyList(),
    val items: List<TaskItem> = emptyList(),
    val stopNagWhenDone: Boolean = true,
    val createdAt: Long = 0,
    val updatedAt: Long = 0,
) {
    val done: Int get() = items.count { it.done }
    val total: Int get() = items.size
    val complete: Boolean get() = items.isNotEmpty() && items.all { it.done }
    val open: List<TaskItem> get() = items.filterNot { it.done }
    val finished: List<TaskItem> get() = items.filter { it.done }.sortedByDescending { it.completedAt }
    val progress: String get() = open.firstOrNull()?.let { "$done of $total done. Next: ${it.title}" }
        ?: "$done of $total done."

    fun rename(value: String, now: Long) = if (value == title) this else copy(title = value, updatedAt = now)

    fun withTags(ids: List<String>, now: Long): TaskList {
        val distinct = ids.distinct()
        return if (distinct == tagIds) this else copy(tagIds = distinct, updatedAt = now)
    }

    fun add(id: String, title: String, now: Long) = copy(items = items + TaskItem(id, title, null, now, now),
        updatedAt = now)

    fun complete(itemId: String, now: Long) = edit(itemId, now) { if (it.done) it else it.copy(completedAt = now) }

    fun untick(itemId: String, now: Long) = edit(itemId, now) { if (it.done) it.copy(completedAt = null) else it }

    fun delete(itemId: String, now: Long) = if (items.none { it.id == itemId }) this
        else copy(items = items.filterNot { it.id == itemId }, updatedAt = now)

    /** Moves an open task between positions in the Open section; done tasks keep their slots. */
    fun moveOpen(from: Int, to: Int, now: Long): TaskList {
        val order = open.toMutableList()
        if (from !in order.indices || to !in order.indices || from == to) return this
        order.add(to, order.removeAt(from))
        val queue = order.iterator()
        return copy(items = items.map { if (it.done) it else queue.next() }, updatedAt = now)
    }

    private fun edit(itemId: String, now: Long, transform: (TaskItem) -> TaskItem): TaskList {
        var changed = false
        val next = items.map { item ->
            if (item.id != itemId) item else transform(item).let {
                if (it == item) item else { changed = true; it.copy(updatedAt = now) }
            }
        }
        return if (changed) copy(items = next, updatedAt = now) else this
    }
}
