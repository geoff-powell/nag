package com.greenmiststudios.nag

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.*
import androidx.compose.material3.adaptive.currentWindowAdaptiveInfo
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteScaffold
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteScaffoldDefaults
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteType
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import com.greenmiststudios.nag.core.Nag
import com.greenmiststudios.nag.core.NagState
import kotlinx.datetime.TimeZone

// Each page is a section in the navigation bar or rail.
internal enum class NagPage(val icon: ImageVector) {
    Nags(Icons.Filled.Notifications),
    Lists(Icons.AutoMirrored.Filled.List),
    Locks(Icons.Filled.Lock),
    Settings(Icons.Filled.Settings),
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun NagScaffold(page: NagPage, snackbar: SnackbarHostState, onPage: (NagPage) -> Unit,
    onNewNag: () -> Unit, onNewList: () -> Unit = {},
    layoutType: NavigationSuiteType = NavigationSuiteScaffoldDefaults.calculateFromAdaptiveInfo(
        currentWindowAdaptiveInfo()),
    content: @Composable () -> Unit) {
    NavigationSuiteScaffold(navigationSuiteItems = {
        NagPage.entries.forEach { section ->
            item(selected = section == page, onClick = { onPage(section) },
                icon = { Icon(section.icon, contentDescription = null) }, label = { Text(section.name) })
        }
    }, layoutType = layoutType) {
        Scaffold(snackbarHost = { SnackbarHost(snackbar) }, topBar = {
            TopAppBar(title = { Text(page.name) })
        }, floatingActionButton = {
            if (page == NagPage.Nags) ExtendedFloatingActionButton(onClick = onNewNag,
                text = { Text("New nag") }, icon = { Icon(Icons.Filled.Add, contentDescription = null) })
            if (page == NagPage.Lists) ExtendedFloatingActionButton(onClick = onNewList,
                text = { Text("New list") }, icon = { Icon(Icons.Filled.Add, contentDescription = null) })
        }) { padding ->
            Box(Modifier.fillMaxSize().padding(padding)) { content() }
        }
    }
}

@Composable
internal fun NagPaneLayout(hasSelection: Boolean, list: @Composable (Modifier) -> Unit,
    detail: @Composable () -> Unit) {
    // Window width, not slot width: the navigation rail takes ~80dp from the content slot.
    val wide = LocalConfiguration.current.screenWidthDp >= 720
    Row(Modifier.fillMaxSize()) {
        if (wide || !hasSelection) list(Modifier.weight(1f))
        if (wide && hasSelection) VerticalDivider()
        if (hasSelection) Column(Modifier.weight(1f)) { detail() }
    }
}

@Composable
internal fun NagList(modifier: Modifier, state: NagState, selected: String?, now: Long, zone: TimeZone,
    onSelect: (String) -> Unit, onClearDone: () -> Unit, onCompletionChange: (Nag) -> Unit) {
    val groups = state.groups(now, zone)
    LazyColumn(modifier, contentPadding = PaddingValues(bottom = 90.dp)) {
        if (state.nags.isEmpty()) item {
            Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Nothing to nag about", style = MaterialTheme.typography.titleLarge)
                Text("Add a nag and get reminders until it is done.")
            }
        }
        val sections = listOf("Now" to groups.now, "Coming up" to groups.later,
            "Future" to groups.future, "Done" to groups.done, "Archived" to groups.archived)
        sections.filter { it.second.isNotEmpty() }.forEach { (title, nags) ->
            item(key = title) {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 8.dp),
                    horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    Text(title, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
                    if (title == "Done" && nags.any { it.completed }) {
                        TextButton(onClick = onClearDone) { Text("Clear") }
                    }
                }
            }
            items(nags, key = { it.id }) { nag ->
                val color = if (selected == nag.id) MaterialTheme.colorScheme.secondaryContainer
                    else MaterialTheme.colorScheme.surface
                Surface(onClick = { onSelect(nag.id) }, color = color) {
                    ListItem(headlineContent = { Text(nag.title, textDecoration =
                        if (nag.completed) TextDecoration.LineThrough else null) },
                        supportingContent = {
                            if (nag.notes.isNotBlank()) Text(nag.notes, maxLines = 2)
                            Text(status(nag, now, zone, state.suppressed(nag)) +
                                (state.listFor(nag)?.let { " · ☑️ ${it.done}/${it.total}" } ?: ""))
                        },
                        leadingContent = if (nag.archived) null else {
                            { NagCheck(nag, now, zone, onCompletionChange) }
                        },
                        colors = ListItemDefaults.colors(containerColor = androidx.compose.ui.graphics.Color.Transparent))
                }
            }
        }
    }
}

@Composable
internal fun NagCheck(nag: Nag, now: Long, zone: TimeZone, onCompletionChange: (Nag) -> Unit) {
    if (nag.isDoneTodayAwaitingNextWindow(now, zone)) {
        Icon(
            Icons.Filled.Refresh,
            contentDescription = "Done today, next window later for ${nag.title}",
            tint = Color(0xFFF9A825),
            modifier = Modifier.padding(12.dp).semantics {
                contentDescription = "Done today, next window later for ${nag.title}"
            },
        )
    } else {
        Checkbox(
            checked = nag.showsFinishedCheck(now, zone),
            modifier = Modifier.semantics {
                contentDescription = if (nag.completed) "Reopen ${nag.title}"
                    else "Mark ${nag.title} done"
            },
            enabled = nag.completed || nag.canComplete(now, zone),
            onCheckedChange = { onCompletionChange(nag) },
        )
    }
}
