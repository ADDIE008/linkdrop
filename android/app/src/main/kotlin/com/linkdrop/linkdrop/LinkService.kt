package com.linkdrop.linkdrop

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

private const val CONNECTED = "connected"
private const val ARRIVED = "arrived"
private const val CONNECTED_ID = 1
const val ARRIVED_ID = 2

/**
 * Keeps Android from suspending the app while it waits for the PC. It does no
 * work itself; the Dart code does the receiving.
 */
class LinkService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val name = intent?.getStringExtra("name") ?: "your PC"
        val notification = builder(this, CONNECTED, "Connection", NotificationManager.IMPORTANCE_LOW)
            .setContentTitle("LinkDrop")
            .setContentText("Ready to receive from $name")
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(CONNECTED_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } else {
            startForeground(CONNECTED_ID, notification)
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Swiping the app away closes it, so stop saying it is connected.
        stopSelf()
    }
}

fun showArrived(context: Context, title: String, text: String) {
    val notification = builder(context, ARRIVED, "New messages and files", NotificationManager.IMPORTANCE_DEFAULT)
        .setContentTitle(title)
        .setContentText(text)
        .setAutoCancel(true)
        .build()
    context.getSystemService(NotificationManager::class.java).notify(ARRIVED_ID, notification)
}

@Suppress("DEPRECATION")
private fun builder(context: Context, channel: String, label: String, importance: Int): Notification.Builder {
    val builder = if (Build.VERSION.SDK_INT >= 26) {
        context.getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(channel, label, importance))
        Notification.Builder(context, channel)
    } else {
        Notification.Builder(context)
    }
    val open = Intent(context, MainActivity::class.java)
        .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
    return builder
        .setSmallIcon(android.R.drawable.stat_notify_chat)
        .setContentIntent(PendingIntent.getActivity(context, 0, open, PendingIntent.FLAG_IMMUTABLE))
}
