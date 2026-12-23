package com.greenmiststudios.nag

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import com.greenmiststudios.nag.core.Nag
import com.greenmiststudios.nag.core.NagState
import com.greenmiststudios.nag.core.TaskList
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.datetime.TimeZone

internal class NagStore(private val context: Context) {
    val preferences = context.getSharedPreferences("nags", Context.MODE_PRIVATE)
    fun read() = preferences.getString("state", null)?.let(NagState::decode) ?: NagState()

    fun update(transform: (NagState) -> NagState): Boolean {
        val before = read()
        val after = transform(before)
        if (after == before) return false
        check(preferences.edit().putString("state", after.encode()).commit()) {
            "Could not save nags"
        }
        val notifications = context.getSystemService(NotificationManager::class.java)
        val previous = before.nags.associateBy { it.id }
        val retained = after.nags.map { it.id }.toSet()
        before.nags.filterNot { it.id in retained }.forEach { notifications.cancel(it.id, 1) }
        after.nags.filter { previous[it.id]?.let { p -> p.revision != it.revision || p.listId != it.listId } == true ||
            after.suppressed(it) }.forEach {
            notifications.cancel(it.id, 1)
        }
        Reminders.schedule(context, after)
        return true
    }
}

internal object Reminders {
    const val FIRE = "com.greenmiststudios.nag.FIRE"
    const val CHANNEL = "nag_reminders"

    fun schedule(context: Context, state: NagState = NagStore(context).read()) {
        val alarm = context.getSystemService(AlarmManager::class.java)
        val pending = PendingIntent.getBroadcast(context, 0,
            Intent(context, ReminderReceiver::class.java).setAction(FIRE),
            PendingIntent.FLAG_IMMUTABLE)
        val now = System.currentTimeMillis()
        val zone = TimeZone.currentSystemDefault()
        val next = state.nags.mapNotNull { state.reminder(it, now, zone) }.minOrNull()
        if (next == null || !canNotify(context)) {
            alarm.cancel(pending)
            return
        }
        val trigger = maxOf(next, now + 500)
        try {
            if (Build.VERSION.SDK_INT < 31 || alarm.canScheduleExactAlarms()) {
                alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, trigger, pending)
                return
            }
        } catch (_: SecurityException) {
            // Access can be revoked between the permission check and registration.
        }
        alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, trigger, pending)
    }

    fun canNotify(context: Context): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(
            CHANNEL, "Nag reminders", NotificationManager.IMPORTANCE_HIGH))
        return manager.areNotificationsEnabled() &&
            manager.getNotificationChannel(CHANNEL).importance != NotificationManager.IMPORTANCE_NONE
    }

    fun show(context: Context, nag: Nag, now: Long, list: TaskList? = null) {
        if (!canNotify(context)) return
        val manager = context.getSystemService(NotificationManager::class.java)
        val open = PendingIntent.getActivity(context, 0,
            Intent(Intent.ACTION_VIEW, list?.let { listUri(it.id) } ?: nagUri(nag.id), context, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE)
        val text = if (list == null) nag.notes.ifBlank { "Reminder due" }
            else listOf(list.progress, nag.notes).filter { it.isNotBlank() }.joinToString("\n")
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_nag)
            .setContentTitle(nag.title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setContentIntent(open)
            .setAutoCancel(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
        if (list != null) {
            notification.addAction(0, "Open list", open)
            list.open.firstOrNull()?.let {
                notification.addAction(0, "Done: ${it.title}", action(context, nag, "tick", list.id, it.id))
            }
            if (nag.canSnooze(now)) notification.addAction(0, "Snooze", action(context, nag, "snooze"))
        } else {
            notification.addAction(0, "Done", action(context, nag, "done"))
            if (nag.canSnooze(now)) notification.addAction(0, "Snooze", action(context, nag, "snooze"))
            if (nag.canStart(now)) notification.addAction(0, "Start", action(context, nag, "start"))
        }
        manager.notify(nag.id, 1, notification.build())
    }

    private fun action(context: Context, nag: Nag, command: String, listId: String? = null, itemId: String? = null): PendingIntent {
        val uri = nagUri(nag.id).buildUpon().appendQueryParameter("revision", nag.revision.toString())
            .appendQueryParameter("alert", nag.lastAlert.toString()).apply {
                if (listId != null) appendQueryParameter("list", listId)
                if (itemId != null) appendQueryParameter("item", itemId)
            }.build()
        return PendingIntent.getBroadcast(context, 0,
            Intent(context, ReminderReceiver::class.java).setAction(command).setData(uri),
            PendingIntent.FLAG_IMMUTABLE)
    }
}

internal fun listUri(id: String): Uri = Uri.parse("nag://list").buildUpon()
    .appendQueryParameter("id", id).build()

internal fun nagUri(id: String): Uri = Uri.parse("nag://nag").buildUpon()
    .appendQueryParameter("id", id).build()

class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val store = NagStore(context)
        val now = System.currentTimeMillis()
        val zone = TimeZone.currentSystemDefault()
        if (intent.action == Reminders.FIRE) {
            if (!Reminders.canNotify(context)) return
            val delivered = mutableListOf<Nag>()
            var lists = emptyList<TaskList>()
            store.update { state ->
                lists = state.lists
                state.copy(nags = state.nags.map { nag ->
                    val r = state.reminder(nag, now, zone)
                    if (r != null && r <= now) {
                        nag.copy(lastAlert = r).also(delivered::add)
                    } else nag
                })
            }
            if (delivered.isEmpty()) Reminders.schedule(context)
            delivered.forEach { nag -> Reminders.show(context, nag, now, lists.firstOrNull { it.id == nag.listId }) }
            return
        }
        if (intent.action !in setOf("done", "start", "snooze", "tick")) {
            Reminders.schedule(context)
            return
        }
        val data = intent.data ?: return
        val changed = store.update { state ->
            val target = state.nags.firstOrNull { nag -> nag.id == data.getQueryParameter("id") &&
                nag.revision.toString() == data.getQueryParameter("revision") &&
                nag.lastAlert.toString() == data.getQueryParameter("alert") } ?: return@update state
            if (intent.action == "tick") {
                val listId = data.getQueryParameter("list")
                val itemId = data.getQueryParameter("item")
                if (listId == null || itemId == null || target.listId != listId) state
                else state.completeTask(listId, itemId, now)
            } else state.copy(nags = state.nags.map { nag ->
                if (nag.id != target.id) nag
                else when (intent.action) {
                    "done" -> nag.complete(now, zone)
                    "start" -> nag.start(now)
                    else -> nag.snooze(now)
                }
            })
        }
        if (changed) {
            val pending = goAsync()
            CoroutineScope(Dispatchers.IO).launch {
                try {
                    refreshWidgets(context)
                } finally {
                    pending.finish()
                }
            }
        }
    }
}
