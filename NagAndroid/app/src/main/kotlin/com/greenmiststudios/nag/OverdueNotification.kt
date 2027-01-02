package com.greenmiststudios.nag

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import com.greenmiststudios.nag.core.NagState
import com.greenmiststudios.nag.core.NotificationAction
import com.greenmiststudios.nag.core.ReminderCommand
import com.greenmiststudios.nag.core.notificationActions
import com.greenmiststudios.nag.core.overdueEnds
import com.greenmiststudios.nag.core.overdueFocus
import kotlinx.datetime.TimeZone

/** A silent, ongoing notification for the oldest overdue nag, rebuilt whenever nags change. */
internal object OverdueNotification {
    private const val CHANNEL = "nag_overdue"
    private const val TAG = "overdue"
    private const val ID = 2

    fun update(context: Context, state: NagState, now: Long = System.currentTimeMillis()) {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Overdue nag", NotificationManager.IMPORTANCE_LOW))
        val nag = state.overdueFocus(now, TimeZone.currentSystemDefault())
        if (nag == null || !manager.areNotificationsEnabled()) {
            manager.cancel(TAG, ID)
            return
        }
        val list = state.listFor(nag)
        val open = PendingIntent.getActivity(context, 1,
            Intent(Intent.ACTION_VIEW, list?.let { listUri(it.id) } ?: nagUri(nag.id), context, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_nag)
            .setContentTitle(nag.title)
            .setContentText(list?.progress ?: "Overdue")
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setShowWhen(true)
            .setWhen(nag.due)
            .setUsesChronometer(true)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
        nag.overdueEnds(now, TimeZone.currentSystemDefault())?.let { notification.setTimeoutAfter(maxOf(it - now, 1)) }
        notificationActions(nag, list, now).forEach {
            when (it) {
                NotificationAction.OpenList -> notification.addAction(0, "Open list", open)
                is NotificationAction.Tick -> notification.addAction(0, "Done: ${it.task.title}",
                    Reminders.action(context, nag, ReminderCommand.Tick, list?.id, it.task.id))
                NotificationAction.Done -> notification.addAction(0, "Done",
                    Reminders.action(context, nag, ReminderCommand.Done))
                NotificationAction.Snooze -> notification.addAction(0, "Snooze",
                    Reminders.action(context, nag, ReminderCommand.Snooze))
                NotificationAction.Start -> Unit
            }
        }
        manager.notify(TAG, ID, notification.build())
    }
}
