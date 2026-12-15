package com.greenmiststudios.nag

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import com.greenmiststudios.nag.core.*
import kotlinx.datetime.TimeZone
import java.time.DayOfWeek
import java.time.Instant
import java.time.ZoneId
import java.time.format.TextStyle
import java.util.Locale
import java.util.UUID

internal fun tagColor(tag: ListTag) = when (tag.color) {
    "red" -> Color(0xFFE53935)
    "pink" -> Color(0xFFD81B60)
    "purple" -> Color(0xFF8E24AA)
    "yellow" -> Color(0xFFF9A825)
    "brown" -> Color(0xFF6D4C41)
    "teal" -> Color(0xFF00897B)
    else -> Color(0xFF757575)
}

internal fun repeatText(nag: Nag, zone: ZoneId = ZoneId.systemDefault()): String {
    val local = Instant.ofEpochMilli(nag.schedule.anchor).atZone(zone)
    val time = timeText(local.hour * 60 + local.minute)
    nag.window?.let { return "${daysLabel(it.weekdays)} ${timeText(it.startMinute)}–${timeText(it.endMinute)}" }
    return when (nag.schedule.repeat) {
        Repeat.Once -> localTime(nag.due, zone)
        Repeat.Daily -> "Daily $time"
        Repeat.Weekdays -> "Weekdays $time"
        Repeat.Weekly -> "${local.dayOfWeek.getDisplayName(TextStyle.SHORT, Locale.getDefault())} $time"
        Repeat.Custom -> "Custom"
        Repeat.EveryDays -> "Every ${nag.schedule.intervalDays} days $time"
        Repeat.Monthly -> "Monthly $time"
    }
}

internal fun daysLabel(days: Set<Int>) = when (days) {
    (1..7).toSet() -> "Daily"
    (1..5).toSet() -> "Weekdays"
    setOf(6, 7) -> "Weekends"
    else -> daysText(days).replace(",", ", ")
}

private fun completedText(time: Long, now: Long, zone: ZoneId): String {
    val day = Instant.ofEpochMilli(time).atZone(zone).toLocalDate()
    val today = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
    return when {
        day == today -> "Today"
        day.isAfter(today.minusDays(7)) -> day.dayOfWeek.getDisplayName(TextStyle.SHORT, Locale.getDefault())
        else -> "${day.month.getDisplayName(TextStyle.SHORT, Locale.getDefault())} ${day.dayOfMonth}"
    }
}

@Composable
internal fun TagLabel(tag: ListTag) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Box(Modifier.size(8.dp).background(tagColor(tag), CircleShape))
        Text(tag.name, style = MaterialTheme.typography.labelMedium)
    }
}

@Composable
internal fun ListsContent(modifier: Modifier, state: NagState, filter: String?, selected: String?,
    onFilter: (String?) -> Unit, onSelect: (String) -> Unit, onNewTag: () -> Unit) {
    val tags = state.tags.associateBy { it.id }
    LazyColumn(modifier, contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 90.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item(key = "filters") {
            // Chips keep a 48dp touch target, 8dp taller than they look on each side, so this and the
            // list's 8dp spacing leave 16dp around the visible chips.
            LazyRow(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                item { FilterChip(selected = filter == null, onClick = { onFilter(null) }, label = { Text("All") }) }
                items(state.tags, key = { it.id }) { tag ->
                    FilterChip(selected = filter == tag.id, onClick = { onFilter(tag.id) }, label = { TagLabel(tag) })
                }
                item { AssistChip(onClick = onNewTag, label = { Text("+ Tag") }) }
            }
        }
        val lists = state.filter(filter)
        if (lists.isEmpty()) item(key = "empty") {
            Column(Modifier.padding(vertical = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(if (state.lists.isEmpty()) "No lists yet" else "No lists with this tag",
                    style = MaterialTheme.typography.titleLarge)
                Text("Add a list to keep track of tasks and get nagged about them.")
            }
        }
        items(lists, key = { it.id }) { list ->
            val nag = state.nagFor(list.id)
            val colors = if (selected == list.id) CardDefaults.cardColors(
                containerColor = MaterialTheme.colorScheme.secondaryContainer) else CardDefaults.cardColors()
            Card(onClick = { onSelect(list.id) }, colors = colors, modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(list.title, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                        Text("${list.done} / ${list.total}")
                    }
                    LinearProgressIndicator(progress = { if (list.total == 0) 0f else list.done.toFloat() / list.total },
                        Modifier.fillMaxWidth())
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            list.tagIds.mapNotNull(tags::get).forEach { TagLabel(it) }
                        }
                        Text(nag?.let { "🔔 ${repeatText(it)}" } ?: "No reminder",
                            style = MaterialTheme.typography.bodySmall)
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ListDetail(list: TaskList, state: NagState, now: Long, zone: TimeZone, onBack: () -> Unit,
    onEdit: () -> Unit, onDelete: () -> Unit, onOpenNag: (String) -> Unit, onToggle: (TaskItem) -> Unit,
    onDeleteItem: (TaskItem) -> Unit, onMove: (Int, Int) -> Unit, onAdd: (String) -> Unit) {
    val javaZone = ZoneId.of(zone.id)
    val nag = state.nagFor(list.id)
    val open = list.open
    val finished = list.finished
    var showDone by rememberSaveable(list.id) { mutableStateOf(true) }
    var newTask by rememberSaveable(list.id) { mutableStateOf("") }
    var moreMenu by remember(list.id) { mutableStateOf(false) }
    LazyColumn(contentPadding = PaddingValues(24.dp, 16.dp, 24.dp, 96.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        item { TextButton(onClick = onBack) { Text("All lists") } }
        item { Text(list.title, style = MaterialTheme.typography.headlineMedium) }
        val tags = state.tags.associateBy { it.id }
        if (list.tagIds.isNotEmpty()) item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { list.tagIds.mapNotNull(tags::get).forEach { TagLabel(it) } }
        }
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = onEdit) { Text("Edit") }
                Box {
                    TextButton(onClick = { moreMenu = true }) { Text("More") }
                    DropdownMenu(expanded = moreMenu, onDismissRequest = { moreMenu = false }) {
                        DropdownMenuItem(text = { Text("Delete list") }, onClick = { moreMenu = false; onDelete() })
                    }
                }
            }
        }
        if (nag != null) item {
            OutlinedCard(onClick = { onOpenNag(nag.id) }, modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("🔔 Nags you: ${repeatText(nag, javaZone)}", style = MaterialTheme.typography.titleSmall)
                    Text(if (state.suppressed(nag)) "List done, reminders paused" else status(nag, now, zone),
                        style = MaterialTheme.typography.bodySmall)
                }
            }
        }
        item {
            Text("Open", Modifier.padding(top = 12.dp), style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.primary)
        }
        items(open, key = { it.id }) { task ->
            val index = open.indexOf(task)
            val swipe = rememberSwipeToDismissBoxState()
            SwipeToDismissBox(swipe, backgroundContent = {
                Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.errorContainer).padding(16.dp),
                    contentAlignment = Alignment.CenterEnd) { Text("Delete") }
            }, onDismiss = { onDeleteItem(task) }) {
                var menu by remember(task.id) { mutableStateOf(false) }
                ListItem(headlineContent = { Text(task.title) },
                    leadingContent = {
                        RadioButton(selected = false, onClick = { onToggle(task) },
                            modifier = Modifier.semantics { contentDescription = "Mark ${task.title} done" })
                    },
                    trailingContent = {
                        Box {
                            TextButton(onClick = { menu = true },
                                modifier = Modifier.semantics { contentDescription = "More for ${task.title}" }) {
                                Text("⋮")
                            }
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                if (index > 0) DropdownMenuItem(text = { Text("Move up") },
                                    onClick = { menu = false; onMove(index, index - 1) })
                                if (index < open.lastIndex) DropdownMenuItem(text = { Text("Move down") },
                                    onClick = { menu = false; onMove(index, index + 1) })
                                DropdownMenuItem(text = { Text("Delete") }, onClick = { menu = false; onDeleteItem(task) })
                            }
                        }
                    })
            }
        }
        item {
            Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(newTask, { newTask = it }, Modifier.weight(1f), label = { Text("Add task") },
                    singleLine = true)
                Button(enabled = newTask.isNotBlank(), onClick = { onAdd(newTask.trim()); newTask = "" }) { Text("Add") }
            }
        }
        if (finished.isNotEmpty()) {
            item {
                Row(Modifier.fillMaxWidth().clickable { showDone = !showDone }.padding(top = 12.dp, bottom = 4.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Text("Done", Modifier.weight(1f),
                        style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
                    Text(if (showDone) "Hide" else "Show", style = MaterialTheme.typography.labelLarge)
                }
            }
            if (showDone) items(finished, key = { it.id }) { task ->
                ListItem(headlineContent = { Text(task.title, textDecoration = TextDecoration.LineThrough) },
                    leadingContent = {
                        RadioButton(selected = true, onClick = { onToggle(task) },
                            modifier = Modifier.semantics { contentDescription = "Reopen ${task.title}" })
                    },
                    trailingContent = {
                        var menu by remember(task.id) { mutableStateOf(false) }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            task.completedAt?.let { Text(completedText(it, now, javaZone)) }
                            Box {
                                TextButton(onClick = { menu = true },
                                    modifier = Modifier.semantics { contentDescription = "More for ${task.title}" }) {
                                    Text("⋮")
                                }
                                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                    DropdownMenuItem(text = { Text("Delete") }, onClick = { menu = false; onDeleteItem(task) })
                                }
                            }
                        }
                    })
            }
        }
    }
}

internal data class ListEdit(val list: TaskList, val newTags: List<ListTag>, val newNag: Nag?, val linkNag: String?)

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ListEditor(list: TaskList, state: NagState, onDismiss: () -> Unit,
    clock: () -> Long = System::currentTimeMillis, zone: ZoneId = ZoneId.systemDefault(), onSave: (ListEdit) -> Unit) {
    val isNew = state.list(list.id) == null
    val tagsById = state.tags.associateBy { it.id }
    var title by rememberSaveable { mutableStateOf(list.title) }
    var tagNames by rememberSaveable { mutableStateOf(ArrayList(list.tagIds.mapNotNull { tagsById[it]?.name })) }
    var tagInput by rememberSaveable { mutableStateOf("") }
    var linked by rememberSaveable { mutableStateOf(state.nagFor(list.id)?.id) }
    var create by rememberSaveable { mutableStateOf(false) }
    var repeat by rememberSaveable { mutableStateOf(Repeat.Daily) }
    var minute by rememberSaveable { mutableIntStateOf(9 * 60) }
    var weekday by rememberSaveable { mutableIntStateOf(Instant.ofEpochMilli(clock()).atZone(zone).dayOfWeek.value) }
    var escalation by rememberSaveable { mutableStateOf(Escalation.Gentle) }
    var stop by rememberSaveable { mutableStateOf(list.stopNagWhenDone) }
    var pickTime by rememberSaveable { mutableStateOf(false) }
    var linkMenu by remember { mutableStateOf(false) }
    var error by rememberSaveable { mutableStateOf<String?>(null) }
    fun addTag(name: String) {
        val clean = name.trim()
        if (clean.isNotEmpty() && tagNames.none { it.equals(clean, ignoreCase = true) }) {
            tagNames = ArrayList(tagNames + clean)
        }
        tagInput = ""
    }
    AlertDialog(onDismissRequest = onDismiss, title = { Text(if (isNew) "New list" else "Edit list") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Field("Name", title, { title = it })
                Text("Tags", style = MaterialTheme.typography.titleMedium)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    tagNames.forEach { name ->
                        InputChip(selected = true, onClick = { tagNames = ArrayList(tagNames - name) },
                            label = { Text(name) }, trailingIcon = { Text("✕") },
                            modifier = Modifier.semantics { contentDescription = "Remove tag $name" })
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(tagInput, { tagInput = it }, Modifier.weight(1f), label = { Text("Add tag") },
                        singleLine = true)
                    TextButton(enabled = tagInput.isNotBlank(), onClick = { addTag(tagInput) }) { Text("Add") }
                }
                val suggestions = state.tags.filter { tag -> tagNames.none { it.equals(tag.name, ignoreCase = true) } }
                if (suggestions.isNotEmpty()) FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.Center) {
                    Text("Suggestions:", Modifier.align(Alignment.CenterVertically))
                    suggestions.forEach { tag -> SuggestionChip(onClick = { addTag(tag.name) }, label = { TagLabel(tag) }) }
                }
                Text("Reminder", style = MaterialTheme.typography.titleMedium)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Nag me about this list", Modifier.weight(1f))
                    Switch(checked = linked != null || create, onCheckedChange = { on ->
                        linked = null
                        create = on
                    })
                }
                val linkedNag = state.nags.firstOrNull { it.id == linked }
                if (linkedNag != null) Text("Linked to ${linkedNag.title} (${repeatText(linkedNag, zone)})")
                if (create) {
                    Choice("Repeats", repeat, listOf(Repeat.Daily, Repeat.Weekdays, Repeat.Weekly), { repeat = it }) { it.name }
                    if (repeat == Repeat.Weekly) FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        (1..7).forEach { day ->
                            FilterChip(selected = day == weekday, onClick = { weekday = day },
                                label = { Text(daysText(setOf(day))) })
                        }
                    }
                    Text("Time", style = MaterialTheme.typography.labelLarge)
                    OutlinedButton(onClick = { pickTime = true }) { Text(timeText(minute)) }
                    Choice("Escalation", escalation, Escalation.entries, { escalation = it }) { it.name }
                }
                if (linkedNag != null || create) Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Stop when list is done", Modifier.weight(1f))
                    Switch(checked = stop, onCheckedChange = { stop = it })
                }
                val candidates = state.nags.filter { !it.archived && it.id != linked }
                if (candidates.isNotEmpty()) Box {
                    TextButton(onClick = { linkMenu = true }) { Text("Link an existing nag") }
                    DropdownMenu(expanded = linkMenu, onDismissRequest = { linkMenu = false }) {
                        candidates.forEach { nag ->
                            DropdownMenuItem(text = { Text(nag.title) }, onClick = {
                                linked = nag.id
                                create = false
                                linkMenu = false
                            })
                        }
                    }
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            Button(onClick = {
                if (title.isBlank()) {
                    error = "Enter a name"
                    return@Button
                }
                val now = clock()
                val byName = state.tags.associateBy { it.name.lowercase() }
                val newTags = tagNames.filter { it.lowercase() !in byName }.mapIndexed { index, name ->
                    ListTag(UUID.randomUUID().toString(), name,
                        TAG_COLORS[(state.tags.size + index) % TAG_COLORS.size], now)
                }
                val ids = tagNames.map { name -> byName[name.lowercase()]?.id
                    ?: newTags.first { it.name == name }.id }
                var saved = list.rename(title.trim(), now).withTags(ids, now)
                if (saved.stopNagWhenDone != stop) saved = saved.copy(stopNagWhenDone = stop, updatedAt = now)
                if (isNew) saved = saved.copy(createdAt = now, updatedAt = now)
                val nag = if (create) {
                    val today = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
                    val anchor = (0..7L).asSequence().map { today.plusDays(it) }
                        .filter { when (repeat) { Repeat.Weekly -> it.dayOfWeek == DayOfWeek.of(weekday); Repeat.Weekdays -> it.dayOfWeek != DayOfWeek.SATURDAY && it.dayOfWeek != DayOfWeek.SUNDAY; else -> true } }
                        .map { it.atTime(minute / 60, minute % 60).atZone(zone).toInstant().toEpochMilli() }
                        .first { it > now }
                    Nag(UUID.randomUUID().toString(), saved.title, Schedule(anchor, repeat),
                        escalation = escalation, listId = saved.id)
                } else null
                onSave(ListEdit(saved, newTags, nag, linked))
            }) { Text("Save") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } })
    if (pickTime) TimeDialog(minute, { pickTime = false }) { minute = it }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun TagEditor(tag: ListTag, isNew: Boolean, onDismiss: () -> Unit, onSave: (ListTag) -> Unit,
    onDelete: () -> Unit) {
    var name by rememberSaveable { mutableStateOf(tag.name) }
    var color by rememberSaveable { mutableStateOf(tag.color) }
    AlertDialog(onDismissRequest = onDismiss, title = { Text(if (isNew) "New tag" else "Edit tag") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Field("Name", name, { name = it })
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TAG_COLORS.forEach { option ->
                        FilterChip(selected = option == color, onClick = { color = option },
                            label = { TagLabel(ListTag("", option, option)) })
                    }
                }
                if (!isNew) TextButton(onClick = onDelete) {
                    Text("Delete tag", color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            Button(enabled = name.isNotBlank(), onClick = { onSave(tag.copy(name = name.trim(), colorName = color)) }) {
                Text("Save")
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } })
}

@Composable
internal fun TagSettings(tags: List<ListTag>, lists: List<TaskList>, onTag: (ListTag?) -> Unit) {
    Text("Tags", style = MaterialTheme.typography.titleLarge)
    if (tags.isEmpty()) Text("Tags group lists, for example work and personal.")
    tags.forEach { tag ->
        val count = lists.count { tag.id in it.tagIds }
        ListItem(headlineContent = { TagLabel(tag) },
            trailingContent = { Text("$count list${if (count == 1) "" else "s"}") },
            modifier = Modifier.clickable { onTag(tag) },
            colors = ListItemDefaults.colors(containerColor = Color.Transparent))
    }
    OutlinedButton(onClick = { onTag(null) }) { Text("New tag") }
}
