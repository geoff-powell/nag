package com.greenmiststudios.nag

import android.app.admin.DeviceAdminReceiver
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.Settings
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.compose.ui.unit.dp
import com.greenmiststudios.nag.core.AppLock
import com.greenmiststudios.nag.core.LockApp
import com.greenmiststudios.nag.core.canChangeLock
import com.greenmiststudios.nag.core.lockableApps
import com.greenmiststudios.nag.core.withSelection

class NagDeviceAdmin : DeviceAdminReceiver()

internal class ManagedAppLock(private val context: Context) {
    private val policy = context.getSystemService(DevicePolicyManager::class.java)
    private val admin = ComponentName(context, NagDeviceAdmin::class.java)
    private val storage = context.getSharedPreferences("app-lock", Context.MODE_PRIVATE)

    val managed: Boolean
        get() = policy.isDeviceOwnerApp(context.packageName) || policy.isProfileOwnerApp(context.packageName)

    val recorded: Set<String> get() = storage.getStringSet("suspended", emptySet()).orEmpty().toSet()
    val selection: Set<String> get() = storage.getStringSet("selection", emptySet()).orEmpty().toSet()

    fun select(packages: Set<String>) {
        storage.edit().putStringSet("selection", packages).apply()
    }

    fun availableApps(): List<LockApp> {
        val manager = context.packageManager
        val settings = Intent(Settings.ACTION_SETTINGS).resolveActivity(manager)?.packageName
        val launchable = manager.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
            .map { LockApp(it.activityInfo.packageName, it.loadLabel(manager).toString()) }
        return lockableApps(launchable, setOf(context.packageName, settings))
    }

    fun engage(): Set<String> {
        check(managed) { "Nag needs managed-device or managed-profile access" }
        return lock().engage(selection, availableApps().map { it.packageName }.toSet(), ::isSuspended)
    }

    fun release(): Set<String> {
        check(managed) { "Managed access is required to restore apps" }
        return lock().release()
    }

    private fun isSuspended(packageName: String): Boolean = try {
        policy.isPackageSuspended(admin, packageName)
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    private fun lock() = AppLock(recorded, save = { packages ->
        check(storage.edit().putStringSet("suspended", packages).commit()) {
            "Could not save which apps need to be restored"
        }
    }) { packages, suspended ->
        policy.setPackagesSuspended(admin, packages.toTypedArray(), suspended).toSet()
            .filter { suspended || isSuspended(it) }.toSet()
    }
}

internal class AppLockSelection(initial: Set<String>) {
    var selected by mutableStateOf(initial)
        private set

    fun update(packageName: String, checked: Boolean): Set<String> {
        selected = selected.withSelection(packageName, checked)
        return selected
    }
}

@Composable
internal fun AppLocks(controller: ManagedAppLock, managed: Boolean, openSettings: () -> Unit) {
    val selection = remember(controller) { AppLockSelection(controller.selection) }
    val context = LocalContext.current
    var recorded by remember(controller) { mutableStateOf(controller.recorded) }
    // The Lock now tile can turn the lock on while this page is open in the background.
    LifecycleResumeEffect(controller) {
        recorded = controller.recorded
        onPauseOrDispose {}
    }
    var message by remember { mutableStateOf<String?>(null) }
    val apps = remember(controller, managed) { if (managed) controller.availableApps() else emptyList() }
    fun changeLock() {
        val releasing = recorded.isNotEmpty()
        message = runCatching {
            val failed = if (releasing) controller.release() else controller.engage()
            if (failed.isEmpty()) null else {
                val names = failed.joinToString { pkg -> apps.firstOrNull { it.packageName == pkg }?.label ?: pkg }
                if (releasing) "Could not restore: $names" else "Could not pause: $names"
            }
        }.getOrElse { it.message ?: "Android could not change the lock" }
        recorded = controller.recorded
        refreshTiles(context)
    }
    AppLocksContent(managed, apps, selection.selected, recorded, message, ::changeLock,
        onSelect = { packageName, checked -> controller.select(selection.update(packageName, checked)) },
        openSettings = openSettings)
}

@Composable
internal fun AppLocksContent(managed: Boolean, apps: List<LockApp>, selection: Set<String>,
    recorded: Set<String>, message: String?, onChangeLock: () -> Unit, onSelect: (String, Boolean) -> Unit,
    openSettings: () -> Unit) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (managed || recorded.isNotEmpty()) {
            item {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Managed app lock", style = MaterialTheme.typography.titleLarge)
                    Text(when {
                        !managed -> "Restore Nag’s management access to release this lock."
                        recorded.isNotEmpty() -> "Lock on · ${recorded.size} apps recorded for restore"
                        else -> "Choose apps to pause in this Android profile."
                    })
                    Button(onClick = onChangeLock,
                        enabled = canChangeLock(managed, recorded, apps, selection)) {
                        Text(if (recorded.isEmpty()) "Turn on lock" else "Turn off lock")
                    }
                    message?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                }
            }
            items(apps, key = { it.packageName }) { app ->
                ListItem(headlineContent = { Text(app.label) }, trailingContent = {
                    Checkbox(checked = app.packageName in selection, enabled = recorded.isEmpty(),
                        onCheckedChange = { checked -> onSelect(app.packageName, checked) })
                })
            }
            item { HorizontalDivider() }
        }
        item {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Digital Wellbeing", style = MaterialTheme.typography.titleLarge)
                Text("In Android Settings, open Digital Wellbeing and parental controls, then Focus mode. Choose apps and turn Focus mode on or off there.")
                Button(onClick = openSettings) { Text("Open Android Settings") }
            }
        }
    }
}
