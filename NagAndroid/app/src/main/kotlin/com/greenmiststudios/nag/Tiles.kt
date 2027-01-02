package com.greenmiststudios.nag

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import com.greenmiststudios.nag.core.LockTileTap
import com.greenmiststudios.nag.core.dueCount
import com.greenmiststudios.nag.core.lockTileTap
import kotlinx.datetime.TimeZone

/** Opens a `nag://` link in Nag and collapses the shade, unlocking first if needed. */
@SuppressLint("StartActivityAndCollapseDeprecated") // The PendingIntent overload only exists on API 34+.
private fun TileService.openLink(link: String) {
    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(link), this, MainActivity::class.java)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    if (Build.VERSION.SDK_INT >= 34) {
        startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
    } else {
        @Suppress("DEPRECATION")
        startActivityAndCollapse(intent)
    }
}

class QuickNagTile : TileService() {
    override fun onStartListening() {
        qsTile?.apply { state = Tile.STATE_INACTIVE }?.updateTile()
    }

    override fun onClick() = openLink("nag://new-nag")
}

class NagsDueTile : TileService() {
    override fun onStartListening() {
        val tile = qsTile ?: return
        val count = NagStore(this).read().dueCount(System.currentTimeMillis(), TimeZone.currentSystemDefault())
        tile.state = if (count > 0) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= 29) tile.subtitle = if (count > 0) "$count due" else "None"
        tile.updateTile()
    }

    override fun onClick() = openLink("nag://nags")
}

class LockNowTile : TileService() {
    override fun onStartListening() {
        val tile = qsTile ?: return
        val on = ManagedAppLock(this).recorded.isNotEmpty()
        tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= 29) tile.subtitle = if (on) "On" else "Off"
        tile.updateTile()
    }

    override fun onClick() {
        val lock = ManagedAppLock(this)
        val managed = lock.managed
        val apps = if (managed) lock.availableApps() else emptyList()
        when (lockTileTap(managed, lock.recorded, apps, lock.selection)) {
            LockTileTap.Engage -> {
                val failed = runCatching { lock.engage() }.getOrNull()
                onStartListening()
                // Send the user to Locks when Android refused some apps, so they see what happened.
                if (failed == null || failed.isNotEmpty()) openLink("nag://locks")
            }
            LockTileTap.OpenLocks -> openLink("nag://locks")
        }
    }
}

/** Asks the system to refresh Nag's tiles after nags or the lock change. */
internal fun refreshTiles(context: Context) {
    listOf(NagsDueTile::class.java, LockNowTile::class.java).forEach {
        TileService.requestListeningState(context, ComponentName(context, it))
    }
}
