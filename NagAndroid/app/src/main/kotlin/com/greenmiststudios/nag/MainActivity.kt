package com.greenmiststudios.nag

import android.Manifest
import android.app.AlarmManager
import android.app.NotificationManager
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.text.format.DateUtils
import androidx.activity.ComponentActivity
import androidx.activity.compose.PredictiveBackHandler
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.activity.ExperimentalActivityApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.lifecycleScope
import com.greenmiststudios.nag.core.*
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.datetime.TimeZone
import java.util.UUID

class MainActivity : ComponentActivity() {
    private lateinit var store: NagStore
    private var state by mutableStateOf(NagState())
    private var selected by mutableStateOf<String?>(null)
    private var draft by mutableStateOf<Nag?>(null)
    private var message by mutableStateOf<String?>(null)
    private lateinit var appLock: ManagedAppLock
    private var locks by mutableStateOf(false)
    private var managed by mutableStateOf(false)
    private var settings by mutableStateOf(false)
    private var lists by mutableStateOf(false)
    private var selectedList by mutableStateOf<String?>(null)
    private var listFilter by mutableStateOf<String?>(null)
    private var listDraft by mutableStateOf<TaskList?>(null)
    private var tagDraft by mutableStateOf<ListTag?>(null)
    private var notificationAccess by mutableStateOf(false)
    private var exactAccess by mutableStateOf(false)
    private val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, _ ->
        state = store.read()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        store = NagStore(this)
        appLock = ManagedAppLock(this)
        state = store.read()
        store.preferences.registerOnSharedPreferenceChangeListener(listener)
        if (savedInstanceState == null) route(intent)
        else {
            selected = savedInstanceState.getString("selected")
            settings = savedInstanceState.getBoolean("settings")
            locks = savedInstanceState.getBoolean("locks")
            lists = savedInstanceState.getBoolean("lists")
            selectedList = savedInstanceState.getString("selectedList")
            listFilter = savedInstanceState.getString("listFilter")
            draft = savedInstanceState.getString("draft")?.let { NagState.decode(it).nags.single() }
            listDraft = savedInstanceState.getString("listDraft")?.let { NagState.decode(it).lists.single() }
            tagDraft = savedInstanceState.getString("tagDraft")?.let { NagState.decode(it).tags.single() }
        }
        setContent {
            val dark = androidx.compose.foundation.isSystemInDarkTheme()
            val colors = when {
                Build.VERSION.SDK_INT >= 31 && dark -> dynamicDarkColorScheme(this)
                Build.VERSION.SDK_INT >= 31 -> dynamicLightColorScheme(this)
                dark -> darkColorScheme()
                else -> lightColorScheme()
            }
            MaterialTheme(colorScheme = colors) { Screen() }
        }
    }

    override fun onResume() {
        super.onResume()
        managed = appLock.managed
        notificationAccess = getSystemService(NotificationManager::class.java).areNotificationsEnabled()
        exactAccess = Build.VERSION.SDK_INT < 31 || getSystemService(AlarmManager::class.java).canScheduleExactAlarms()
        Reminders.schedule(this)
    }

    private val requestNotifications = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        notificationAccess = getSystemService(NotificationManager::class.java).areNotificationsEnabled()
        Reminders.schedule(this)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString("selected", selected)
        outState.putBoolean("settings", settings)
        outState.putBoolean("locks", locks)
        outState.putBoolean("lists", lists)
        outState.putString("selectedList", selectedList)
        outState.putString("listFilter", listFilter)
        draft?.let { outState.putString("draft", NagState(nags = listOf(it)).encode()) }
        listDraft?.let { outState.putString("listDraft", NagState(lists = listOf(it)).encode()) }
        tagDraft?.let { outState.putString("tagDraft", NagState(tags = listOf(it)).encode()) }
    }

    override fun onDestroy() {
        store.preferences.unregisterOnSharedPreferenceChangeListener(listener)
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        route(intent)
    }

    private fun newNag(title: String = "") = Nag(UUID.randomUUID().toString(), title,
        Schedule(System.currentTimeMillis()))

    private fun route(intent: Intent) {
        val now = System.currentTimeMillis()
        if (intent.action == Intent.ACTION_SEND && intent.type == "text/plain") {
            val text = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()?.takeIf { it.isNotEmpty() } ?: return
            val link = Uri.parse(text)
            if (link.scheme.equals("nag", ignoreCase = true)) routeLink(link, now)
            else draft = newNag(text.lineSequence().first().take(200)).copy(notes = text)
        } else if (intent.action == Intent.ACTION_VIEW) {
            intent.data?.let { routeLink(it, now) }
        }
    }

    private fun routeLink(uri: Uri, now: Long) {
        if (!uri.scheme.equals("nag", ignoreCase = true) || !uri.isHierarchical) return
        runCatching {
            draft = null
            settings = false
            locks = false
            lists = false
            selected = null
            selectedList = null
            when ((uri.host ?: uri.path?.trim('/'))?.lowercase()) {
                "nags" -> Unit
                "new-nag", "newnag" -> draft = newNag()
                "nag" -> {
                    val id = uri.getQueryParameter("id")
                    selected = state.nags.firstOrNull { it.id.equals(id, ignoreCase = true) }?.id
                        ?: error("Nag not found on this device")
                }
                "add", "new" -> save(nagFromLink(uri, now, state.nags))
                "lists" -> lists = true
                "list" -> {
                    val id = uri.getQueryParameter("id")
                    lists = true
                    selectedList = state.lists.firstOrNull { it.id.equals(id, ignoreCase = true) }?.id
                        ?: error("List not found on this device")
                }
                "locks", "unlock" -> locks = true
                "scan" -> error("Scan proof is unavailable on Android")
                else -> error("Unknown Nag link")
            }
        }.onFailure { message = it.message ?: "Could not open Nag link" }
    }

    private fun change(transform: (NagState) -> NagState) {
        if (store.update(transform)) lifecycleScope.launch { refreshWidgets(this@MainActivity) }
    }

    private fun save(nag: Nag) {
        val now = System.currentTimeMillis()
        val zone = TimeZone.currentSystemDefault()
        change { it.save(nag, now, zone) }
        selected = nag.id
        draft = null
    }

    private fun updateNag(id: String, transform: (Nag) -> Nag) {
        change { state -> state.copy(nags = state.nags.map { if (it.id == id) transform(it) else it }) }
    }

    private fun showPage(lists: Boolean = false, locks: Boolean = false, settings: Boolean = false) {
        this.lists = lists
        this.locks = locks
        this.settings = settings
    }

    private fun openList(id: String) {
        draft = null
        showPage(lists = true)
        selectedList = id
    }

    private fun openNag(id: String) {
        showPage()
        selected = id
    }

    private fun saveList(edit: ListEdit) {
        val now = System.currentTimeMillis()
        val zone = TimeZone.currentSystemDefault()
        change { before ->
            val current = before.list(edit.list.id)
            val list = current?.rename(edit.list.title, now)?.withTags(edit.list.tagIds, now)?.let {
                if (it.stopNagWhenDone == edit.list.stopNagWhenDone) it
                else it.copy(stopNagWhenDone = edit.list.stopNagWhenDone, updatedAt = now)
            } ?: edit.list
            val state = edit.newTags.fold(before) { state, tag -> state.saveTag(tag) }.saveList(list)
            when {
                edit.newNag != null -> state.save(edit.newNag, now, zone).link(edit.newNag.id, list.id)
                edit.linkNag != null -> state.link(edit.linkNag, list.id)
                else -> state.unlink(list.id)
            }
        }
        selectedList = edit.list.id
        listDraft = null
    }

    private fun updateList(id: String, transform: (NagState, Long) -> NagState) {
        change { transform(it, System.currentTimeMillis()) }
    }

    @OptIn(ExperimentalActivityApi::class)
    @Composable
    private fun Screen() {
        var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
        LaunchedEffect(Unit) {
            while (true) {
                now = System.currentTimeMillis()
                delay(1_000)
            }
        }
        val zone = TimeZone.currentSystemDefault()
        val snackbar = remember { SnackbarHostState() }
        val scope = rememberCoroutineScope()
        var undoJob by remember { mutableStateOf<Job?>(null) }
        fun complete(nag: Nag) {
            val before = store.read().nags.firstOrNull { it.id == nag.id } ?: return
            val after = before.complete(System.currentTimeMillis(), zone)
            if (after == before) return
            updateNag(before.id) { after }
            undoJob?.cancel()
            undoJob = scope.launch {
                if (snackbar.showSnackbar("Marked done", "Undo", duration = SnackbarDuration.Short)
                    == SnackbarResult.ActionPerformed) {
                    updateNag(before.id) {
                        if (it.revision == after.revision) before.copy(revision = it.revision + 1) else it
                    }
                }
            }
        }
        var deletion by remember { mutableStateOf<Nag?>(null) }
        var listDeletion by remember { mutableStateOf<TaskList?>(null) }
        val current = state.nags.firstOrNull { it.id == selected }
        val currentList = state.list(selectedList)
        val editor = draft
        val listEditor = listDraft
        val tagEditor = tagDraft
        PredictiveBackHandler(editor != null || listEditor != null || tagEditor != null || settings || locks ||
            lists || selected != null) { progress ->
            progress.collect {}
            when {
                editor != null -> draft = null
                listEditor != null -> listDraft = null
                tagEditor != null -> tagDraft = null
                settings -> settings = false
                locks -> locks = false
                lists && selectedList != null -> selectedList = null
                lists -> lists = false
                else -> selected = null
            }
        }
        val page = when {
            settings -> NagPage.Settings
            locks -> NagPage.Locks
            lists -> NagPage.Lists
            else -> NagPage.Nags
        }
        fun newTag() = ListTag(UUID.randomUUID().toString(), "", TAG_COLORS[state.tags.size % TAG_COLORS.size])
        NagScaffold(page, snackbar, onPage = { target ->
            if (target == NagPage.Nags && page == NagPage.Nags) selected = null
            if (target == NagPage.Lists && page == NagPage.Lists) selectedList = null
            showPage(lists = target == NagPage.Lists, locks = target == NagPage.Locks,
                settings = target == NagPage.Settings)
        }, onNewNag = { draft = newNag() }, onNewList = { listDraft = TaskList(UUID.randomUUID().toString(), "") }) {
            if (settings) {
                SettingsContent(state.quiet, notificationAccess, exactAccess,
                    onNotifications = {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
                            !store.preferences.getBoolean("askedNotifications", false)) {
                            store.preferences.edit().putBoolean("askedNotifications", true).apply()
                            requestNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
                        } else startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName))
                    },
                    onExact = {
                        if (Build.VERSION.SDK_INT >= 31) startActivity(Intent(
                            Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:$packageName")))
                    },
                    onSave = { quiet ->
                        change { it.copy(quiet = quiet) }
                        scope.launch { snackbar.showSnackbar("Quiet hours saved") }
                    },
                    tags = state.tags, lists = state.lists, onTag = { tagDraft = it ?: newTag() })
            } else if (lists) {
                NagPaneLayout(hasSelection = currentList != null, list = { modifier ->
                    ListsContent(modifier, state, listFilter.takeIf { id -> state.tags.any { it.id == id } },
                        selectedList, onFilter = { listFilter = it }, onSelect = { selectedList = it },
                        onNewTag = { tagDraft = newTag() })
                }, detail = {
                    if (currentList != null) ListDetail(currentList, state, now, zone,
                        onBack = { selectedList = null },
                        onEdit = { listDraft = currentList },
                        onDelete = { listDeletion = currentList },
                        onOpenNag = ::openNag,
                        onToggle = { task ->
                            updateList(currentList.id) { s, time ->
                                if (task.done) s.untickTask(currentList.id, task.id, time)
                                else s.completeTask(currentList.id, task.id, time)
                            }
                        },
                        onDeleteItem = { task -> updateList(currentList.id) { s, time ->
                            s.updateList(currentList.id) { it.delete(task.id, time) } } },
                        onMove = { from, to -> updateList(currentList.id) { s, time ->
                            s.updateList(currentList.id) { it.moveOpen(from, to, time) } } },
                        onAdd = { title -> updateList(currentList.id) { s, time ->
                            s.updateList(currentList.id) { it.add(UUID.randomUUID().toString(), title, time) } } })
                })
            } else if (locks) {
                AppLocks(appLock, managed) { startActivity(Intent(Settings.ACTION_SETTINGS)) }
            } else {
                NagPaneLayout(hasSelection = current != null, list = { modifier ->
                    NagList(modifier, state, selected, now, zone, onSelect = { selected = it }, onClearDone = {
                        change { it.copy(nags = it.nags.filterNot { nag -> nag.completed && !nag.archived }) }
                    }, onCompletionChange = { nag ->
                        if (nag.completed) updateNag(nag.id, Nag::reopen)
                        else complete(nag)
                    })
                }, detail = {
                    if (current != null) NagDetail(current, now, zone,
                        onEdit = { draft = current },
                        onShare = { share(current) },
                        onDone = { complete(current) },
                        onStart = { updateNag(current.id) { it.start(System.currentTimeMillis()) } },
                        onSnooze = { minutes -> updateNag(current.id) { it.snooze(System.currentTimeMillis(), minutes) } },
                        onReopen = { updateNag(current.id, Nag::reopen) },
                        onArchive = { updateNag(current.id) { it.archive(!it.archived) } },
                        onDuplicate = {
                            save(current.copy(id = UUID.randomUUID().toString(), title = "${current.title} copy",
                                externalId = null, listId = null))
                        },
                        onDelete = { deletion = current },
                        list = state.listFor(current), suppressed = state.suppressed(current),
                        onOpenList = { current.listId?.let(::openList) })
                })
            }
        }
        if (editor != null) key(editor.id) {
            val linked = state.listFor(editor)
            NagEditor(editor, { draft = null }, list = linked, onOpenList = { linked?.id?.let(::openList) },
                onSave = ::save)
        }
        if (listEditor != null) key(listEditor.id) {
            ListEditor(listEditor, state, { listDraft = null }, onSave = ::saveList)
        }
        if (tagEditor != null) key(tagEditor.id) {
            TagEditor(tagEditor, state.tags.none { it.id == tagEditor.id }, { tagDraft = null },
                onSave = { tag ->
                    change { it.saveTag(tag.copy(updatedAt = System.currentTimeMillis())) }
                    tagDraft = null
                },
                onDelete = {
                    change { it.deleteTag(tagEditor.id, System.currentTimeMillis()) }
                    if (listFilter == tagEditor.id) listFilter = null
                    tagDraft = null
                })
        }
        listDeletion?.let { list ->
            AlertDialog(onDismissRequest = { listDeletion = null },
                title = { Text("Delete list?") }, text = { Text(list.title) },
                confirmButton = { TextButton(onClick = {
                    change { it.deleteList(list.id) }
                    listDeletion = null
                    selectedList = null
                }) { Text("Delete") } },
                dismissButton = { TextButton(onClick = { listDeletion = null }) { Text("Cancel") } })
        }
        deletion?.let { nag ->
            AlertDialog(onDismissRequest = { deletion = null },
                title = { Text("Delete nag?") }, text = { Text(nag.title) },
                confirmButton = { TextButton(onClick = {
                    change { it.copy(nags = it.nags.filterNot { item -> item.id == nag.id }) }
                    deletion = null
                    selected = null
                }) { Text("Delete") } },
                dismissButton = { TextButton(onClick = { deletion = null }) { Text("Cancel") } })
        }
        val alert = message
        if (alert != null) AlertDialog(onDismissRequest = { message = null },
            text = { Text(alert) }, confirmButton = { TextButton(onClick = { message = null }) { Text("OK") } })
    }

    private fun share(nag: Nag) {
        if (nag.window != null) {
            message = "Nag links can't carry a time window."
            return
        }
        if (nag.schedule.repeat == Repeat.Custom && nag.schedule.slots.map { it.days }.distinct().size > 1) {
            message = "Nag links need the same weekdays for all custom times."
            return
        }
        val link = Uri.parse("nag://add").buildUpon()
            .appendQueryParameter("title", nag.title)
            .appendQueryParameter("notes", nag.notes)
            .appendQueryParameter("at", localTime(nag.schedule.anchor).replace(' ', 'T'))
            .appendQueryParameter("every", nag.interval.toString())
            .appendQueryParameter("escalation", nag.escalation.name.lowercase())
            .appendQueryParameter("snooze", nag.snoozeMinutes.toString())
            .appendQueryParameter("snoozes", nag.snoozeLimit?.toString() ?: "unlimited")
        val schedule = nag.schedule
        // NagLink uses one weekday set for all custom times.
        link.appendQueryParameter("repeat", if (schedule.repeat == Repeat.EveryDays) "every_days"
            else schedule.repeat.name.lowercase())
        if (schedule.repeat == Repeat.EveryDays) link.appendQueryParameter("every_days", schedule.intervalDays.toString())
        if (schedule.repeat == Repeat.Monthly) link.appendQueryParameter("month_day", schedule.monthDay.toString())
        if (schedule.repeat == Repeat.Custom) {
            link.appendQueryParameter("times", schedule.slots.joinToString(",") { timeText(it.minute) })
            link.appendQueryParameter("days", daysText(schedule.slots.first().days))
        }
        nag.link?.let { link.appendQueryParameter("link", it) }
        startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, link.build().toString()), null))
    }
}

internal fun status(nag: Nag, now: Long, zone: TimeZone, suppressed: Boolean = false): String {
    fun relative(time: Long) = DateUtils.getRelativeTimeSpanString(time, now, DateUtils.MINUTE_IN_MILLIS)
    fun elapsed(since: Long): String {
        val minutes = ((now - since) / 60_000).coerceAtLeast(0)
        return if (minutes < 60) "${minutes}m" else "${minutes / 60}h ${minutes % 60}m"
    }
    val started = nag.started
    val snoozed = nag.snoozed
    val completed = nag.lastCompleted
    return when {
        nag.archived -> "Archived"
        suppressed && !nag.completed -> "List done, reminders paused"
        nag.completed -> completed?.let { "Done ${relative(it)}" } ?: "Done"
        snoozed != null && snoozed > now -> "Snoozed until ${localTime(snoozed, java.time.ZoneId.of(zone.id))}"
        started != null -> "Started ${elapsed(started)} ago" +
            if (now < started + nag.workMinutes * 60_000L) "" else " / checking in"
        nag.due <= now && nag.window?.contains(now, zone) == false &&
            nag.window?.instances(now, zone)?.firstOrNull() != null ->
            "Outside its hours · back ${relative(nag.window!!.instances(now, zone).first().start)}"
        nag.due <= now -> {
            val due = if (now - nag.due < 60_000) "Due now" else "Overdue ${elapsed(nag.due)}"
            val remaining = nag.snoozeLimit?.let { (it - nag.snoozes).coerceAtLeast(0) }
            if (remaining == null) due else "$due / $remaining snooze${if (remaining == 1) "" else "s"} left"
        }
        completed != null && sameLocalDay(completed, now, zone) -> "Done today / next ${relative(nag.due)}"
        else -> "Starts ${relative(nag.due)}"
    }
}

private fun sameLocalDay(first: Long, second: Long, zone: TimeZone): Boolean {
    val javaZone = java.time.ZoneId.of(zone.id)
    return java.time.Instant.ofEpochMilli(first).atZone(javaZone).toLocalDate() ==
        java.time.Instant.ofEpochMilli(second).atZone(javaZone).toLocalDate()
}

@Composable
internal fun NagDetail(nag: Nag, now: Long, zone: TimeZone, onEdit: () -> Unit,
    onShare: () -> Unit, onDone: () -> Unit, onStart: () -> Unit, onSnooze: (Int) -> Unit,
    onReopen: () -> Unit, onArchive: () -> Unit, onDuplicate: () -> Unit, onDelete: () -> Unit,
    list: TaskList? = null, suppressed: Boolean = false, onOpenList: () -> Unit = {}) {
    val context = LocalContext.current
    var snoozeMenu by remember(nag.id) { mutableStateOf(false) }
    var moreMenu by remember(nag.id) { mutableStateOf(false) }
    LazyColumn(contentPadding = PaddingValues(24.dp, 16.dp, 24.dp, 96.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item { Text(nag.title, style = MaterialTheme.typography.headlineMedium) }
        item { Text(status(nag, now, zone, suppressed)) }
        nag.window?.let { window -> item { Text(window.summary(::timeText)) } }
        if (nag.notes.isNotBlank()) item { Text(nag.notes) }
        if (list != null) item {
            OutlinedButton(onClick = onOpenList) { Text("☑️ ${list.title} · ${list.done}/${list.total}") }
        }
        if (nag.link != null) {
            val uri = Uri.parse(nag.link)
            if (uri.scheme?.lowercase() in setOf("http", "https")) item {
                TextButton(onClick = { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, uri)) } }) {
                    Text("Open source")
                }
            }
        }
        item {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (nag.canComplete(now, zone)) Button(onClick = onDone) { Text("Done") }
                if (nag.completed && !nag.archived) Button(onClick = onReopen) { Text("Reopen") }
                if (nag.canSnooze(now)) Box {
                    OutlinedButton(onClick = { snoozeMenu = true }) { Text("Snooze") }
                    DropdownMenu(expanded = snoozeMenu, onDismissRequest = { snoozeMenu = false }) {
                        listOf(5 to "5 minutes", 15 to "15 minutes", 60 to "1 hour").forEach { (minutes, label) ->
                            DropdownMenuItem(text = { Text(label) }, onClick = {
                                snoozeMenu = false
                                onSnooze(minutes)
                            })
                        }
                    }
                }
                if (nag.canStart(now)) OutlinedButton(onClick = onStart) { Text("Start") }
            }
        }
        item {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = onEdit) { Text("Edit") }
                TextButton(onClick = onShare) { Text("Share") }
                Box {
                    TextButton(onClick = { moreMenu = true }) { Text("More") }
                    DropdownMenu(expanded = moreMenu, onDismissRequest = { moreMenu = false }) {
                        listOf(
                            (if (nag.archived) "Restore" else "Archive") to onArchive,
                            "Duplicate" to onDuplicate,
                            "Delete" to onDelete,
                        ).forEach { (label, action) ->
                            DropdownMenuItem(text = { Text(label) }, onClick = { moreMenu = false; action() })
                        }
                    }
                }
            }
        }
    }
}
