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
import com.greenmiststudios.nag.core.NagLink
import com.greenmiststudios.nag.core.NagState
import com.greenmiststudios.nag.core.NotificationAction
import com.greenmiststudios.nag.core.ReminderCommand
import com.greenmiststudios.nag.core.TaskList
import com.greenmiststudios.nag.core.deliver
import com.greenmiststudios.nag.core.handle
import com.greenmiststudios.nag.core.nextReminder
import com.greenmiststudios.nag.core.notificationActions
import com.greenmiststudios.nag.core.staleNotifications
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
        before.staleNotifications(after).forEach { notifications.cancel(it, 1) }
        Reminders.schedule(context, after)
        OverdueNotification.update(context, after)
        refreshTiles(context)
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
        val next = state.nextReminder(now, zone)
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
        notificationActions(nag, list, now).forEach {
            when (it) {
                NotificationAction.OpenList -> notification.addAction(0, "Open list", open)
                is NotificationAction.Tick -> notification.addAction(0, "Done: ${it.task.title}",
                    action(context, nag, ReminderCommand.Tick, list?.id, it.task.id))
                NotificationAction.Done -> notification.addAction(0, "Done", action(context, nag, ReminderCommand.Done))
                NotificationAction.Snooze -> notification.addAction(0, "Snooze",
                    action(context, nag, ReminderCommand.Snooze))
                NotificationAction.Start -> notification.addAction(0, "Start", action(context, nag, ReminderCommand.Start))
            }
        }
        manager.notify(nag.id, 1, notification.build())
    }

    fun action(context: Context, nag: Nag, command: ReminderCommand, listId: String? = null,
        itemId: String? = null): PendingIntent = PendingIntent.getBroadcast(context, 0,
        Intent(context, ReminderReceiver::class.java).setAction(command.command)
            .setData(Uri.parse(NagLink.action(nag, listId, itemId))),
        PendingIntent.FLAG_IMMUTABLE)
}

internal fun listUri(id: String): Uri = Uri.parse(NagLink.list(id))

internal fun nagUri(id: String): Uri = Uri.parse(NagLink.nag(id))

class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val store = NagStore(context)
        val now = System.currentTimeMillis()
        val zone = TimeZone.currentSystemDefault()
        if (intent.action == Reminders.FIRE) {
            if (!Reminders.canNotify(context)) return
            var delivered = emptyList<Nag>()
            var lists = emptyList<TaskList>()
            store.update { state ->
                lists = state.lists
                state.deliver(now, zone).also { delivered = it.second }.first
            }
            if (delivered.isEmpty()) {
                Reminders.schedule(context)
                OverdueNotification.update(context, store.read(), now)
            }
            delivered.forEach { nag -> Reminders.show(context, nag, now, lists.firstOrNull { it.id == nag.listId }) }
            return
        }
        val command = ReminderCommand.of(intent.action)
        if (command == null) {
            Reminders.schedule(context)
            OverdueNotification.update(context, store.read(), now)
            return
        }
        val data = intent.data ?: return
        val changed = store.update { state -> state.handle(command, data::getQueryParameter, now, zone) }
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
