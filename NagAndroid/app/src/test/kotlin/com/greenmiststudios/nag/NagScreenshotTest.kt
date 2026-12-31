package com.greenmiststudios.nag

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import app.cash.paparazzi.DeviceConfig
import app.cash.paparazzi.Paparazzi
import com.android.resources.Density
import com.android.resources.LayoutDirection as DeviceLayoutDirection
import com.android.resources.NightMode
import com.android.resources.ScreenOrientation
import com.android.resources.ScreenSize
import com.greenmiststudios.nag.core.ListTag
import com.greenmiststudios.nag.core.LockApp
import com.greenmiststudios.nag.core.Nag
import com.greenmiststudios.nag.core.NagWindow
import com.greenmiststudios.nag.core.Repeat
import com.greenmiststudios.nag.core.Slot
import com.greenmiststudios.nag.core.TaskItem
import com.greenmiststudios.nag.core.TaskList
import com.greenmiststudios.nag.core.NagState
import com.greenmiststudios.nag.core.QuietHours
import com.greenmiststudios.nag.core.Schedule
import kotlinx.datetime.TimeZone
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import java.time.Instant

class NagScreenshotTest {
    @get:Rule
    val paparazzi = Paparazzi(deviceConfig = phone, maxPercentDifference = 0.0, supportsRtl = true)

    @Test fun phoneList() = snapshot {
        Nags()
    }

    @Test fun phoneEmpty() = snapshot {
        Nags(state = NagState())
    }

    @Test fun phoneDetail() = snapshot {
        Nags(selected = overdue)
    }

    @Test fun phoneDetailRtlLarge() = snapshot(phone.copy(fontScale = 1.5f), rtl = true) {
        Nags(selected = overdue)
    }

    @Test fun tabletSelection() = snapshot(tablet) {
        Nags(selected = overdue)
    }

    @Test fun tabletSelectionDarkRtl() = snapshot(tablet.copy(fontScale = 1.5f), dark = true, rtl = true) {
        Nags(selected = overdue)
    }

    @Test fun narrowTabletSelection() = snapshot(tablet.copy(screenWidth = 768, screenHeight = 700)) {
        Nags(selected = overdue)
    }

    @Test fun phoneEditorDarkLarge() = snapshot(phone.copy(fontScale = 1.5f), dark = true) {
        Nags()
        NagEditor(overdue, {}, clock = { now }, zone = TimeZone.UTC) {}
    }

    @Test fun phoneSettings() = snapshot {
        Shell(NagPage.Settings) {
            SettingsContent(QuietHours(start = 1320, end = 420), notifications = false, exact = false,
                onNotifications = {}, onExact = {}, onSave = {}, tags = tags, lists = lists)
        }
    }

    @Test fun phoneLists() = snapshot {
        Lists()
    }

    @Test fun phoneListsEmpty() = snapshot {
        Lists(state = NagState(tags = tags))
    }

    @Test fun phoneListDetail() = snapshot {
        Lists(selected = sprint)
    }

    @Test fun tabletListSelectionDarkRtl() = snapshot(tablet.copy(fontScale = 1.5f), dark = true, rtl = true) {
        Lists(selected = chores)
    }

    @Test fun phoneListEditor() = snapshot {
        Lists()
        ListEditor(chores, withLists, {}, clock = { now }, zone = TimeZone.UTC) {}
    }

    @Test fun phoneEditorWindow() = snapshot {
        Nags()
        NagEditor(windowed, {}, clock = { now }, zone = TimeZone.UTC, list = chores) {}
    }

    @Test fun phoneListCheckStates() = snapshot {
        val tomorrow = now + 21 * 60 * 60_000
        val window = NagWindow(570, 1020, (1..7).toSet(), 30)
        Nags(state = NagState(listOf(
            Nag("hydrate", "Hydrate", Schedule(tomorrow, Repeat.Custom, slots = listOf(Slot(570, (1..7).toSet()))),
                due = tomorrow, window = window),
            Nag("stand", "Stand up", Schedule(tomorrow, Repeat.Custom, slots = listOf(Slot(570, (1..7).toSet()))),
                due = tomorrow, lastCompleted = now - 30 * 60_000, window = window),
            Nag("stretch", "Stretch", Schedule(tomorrow, Repeat.Daily), due = tomorrow,
                lastCompleted = now - 30 * 60_000),
        )))
    }

    @Test fun tabletLocksDark() = snapshot(tablet, dark = true) {
        Shell(NagPage.Locks) {
            AppLocksContent(managed = true, apps = listOf(
                LockApp("example.social", "Social"),
                LockApp("example.video", "Video"),
            ), selection = setOf("example.social"), recorded = emptySet(), message = null,
                onChangeLock = {}, onSelect = { _, _ -> }, openSettings = {})
        }
    }

    private fun snapshot(
        device: DeviceConfig = phone,
        dark: Boolean = false,
        rtl: Boolean = false,
        content: @Composable () -> Unit,
    ) {
        paparazzi.unsafeUpdateConfig(deviceConfig = device.copy(
            nightMode = if (dark) NightMode.NIGHT else NightMode.NOTNIGHT,
            layoutDirection = if (rtl) DeviceLayoutDirection.RTL else DeviceLayoutDirection.LTR,
            locale = if (rtl) "ar" else device.locale,
        ))
        paparazzi.snapshot {
            assertEquals("Paparazzi layout direction", if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                LocalLayoutDirection.current)
            MaterialTheme(colorScheme = if (dark) darkColorScheme() else lightColorScheme(), content = content)
        }
    }

    @Composable
    private fun Nags(state: NagState = populated, selected: Nag? = null) {
        Shell(NagPage.Nags) {
            NagPaneLayout(hasSelection = selected != null, list = { modifier ->
                NagList(modifier, state, selected?.id, now, TimeZone.UTC,
                    onSelect = {}, onClearDone = {}, onCompletionChange = {})
            }, detail = {
                if (selected != null) NagDetail(selected, now, TimeZone.UTC,
                    onEdit = {}, onShare = {}, onDone = {}, onStart = {}, onSnooze = {},
                    onReopen = {}, onArchive = {}, onDuplicate = {}, onDelete = {})
            })
        }
    }

    @Composable
    private fun Lists(state: NagState = withLists, selected: TaskList? = null) {
        Shell(NagPage.Lists) {
            NagPaneLayout(hasSelection = selected != null, list = { modifier ->
                ListsContent(modifier, state, null, selected?.id, onFilter = {}, onSelect = {}, onNewTag = {})
            }, detail = {
                if (selected != null) ListDetail(selected, state, now, TimeZone.UTC, onBack = {}, onEdit = {},
                    onDelete = {}, onOpenNag = {}, onToggle = {}, onDeleteItem = {}, onMove = { _, _ -> }, onAdd = {})
            })
        }
    }

    @Composable
    private fun Shell(page: NagPage, content: @Composable () -> Unit) {
        NagScaffold(page, remember { SnackbarHostState() }, onPage = {}, onNewNag = {},
            content = content)
    }

    private companion object {
        val phone = DeviceConfig(screenWidth = 412, screenHeight = 892, density = Density.MEDIUM,
            xdpi = 160, ydpi = 160, locale = "en-rUS")
        val tablet = phone.copy(screenWidth = 1024, screenHeight = 800,
            orientation = ScreenOrientation.LANDSCAPE, size = ScreenSize.LARGE)
        val now = Instant.parse("2025-01-15T12:00:00Z").toEpochMilli()
        val overdue = Nag("water", "Water the balcony plants", Schedule(now - 45 * 60_000),
            notes = "Check the small pots first.", snoozeLimit = 3, revision = 1)
        val populated = NagState(listOf(
            overdue,
            Nag("library", "Return library books", Schedule(now + 3 * 60 * 60_000)),
            Nag("garden", "Plan the spring garden", Schedule(now + 3 * 24 * 60 * 60_000)),
            Nag("coffee", "Buy coffee beans", Schedule(now - 2 * 60 * 60_000),
                completed = true, lastCompleted = now - 30 * 60_000),
            Nag("filter", "Replace water filter", Schedule(now), archived = true),
        ))
        val tags = listOf(ListTag("work", "work", "teal"), ListTag("personal", "personal", "purple"))
        private fun tasks(vararg titles: String, done: Int) = titles.mapIndexed { index, title ->
            TaskItem(title, title, if (index < done) now - index * 26 * 60 * 60_000L else null)
        }
        val sprint = TaskList("sprint", "Sprint follow-ups", listOf("work"), tasks("Send status update",
            "File perf bug", "Merge auth fix", "Reply to API review comments", "Update rollout doc",
            "Book retro room", "Chase design sign-off", done = 3))
        val chores = TaskList("chores", "Weekend chores", listOf("personal"), tasks("Clean gutters", "Mow lawn",
            "Wash car", "Sweep garage", "Water plants", done = 0).let { listOf(it[0].copy(completedAt = now)) + it.drop(1) })
        val packing = TaskList("packing", "Trip packing", listOf("personal"), tasks("Passport", "Charger", done = 0))
        val lists = listOf(sprint, chores, packing)
        val windowed = Nag("stretch", "Stretch", Schedule(now, Repeat.Custom, slots = listOf(Slot(570, (1..5).toSet()))),
            window = NagWindow(570, 1020, (1..5).toSet(), 30), listId = "chores", revision = 1)
        val withLists = populated.copy(nags = populated.nags + listOf(
            Nag("sprint-nag", "Sprint follow-ups", Schedule(now - 3 * 60 * 60_000, Repeat.Daily), listId = "sprint"),
            windowed), lists = lists, tags = tags)
    }
}
