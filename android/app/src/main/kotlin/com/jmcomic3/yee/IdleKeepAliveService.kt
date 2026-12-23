package com.jmcomic3.yee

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

/**
 * Keeps the process in the foreground-service state while the idle task runs in
 * the background, so Android does not deny background network access (Battery
 * Saver blocks background apps that are not on the power-save allowlist).
 *
 * The service is started only while the app is still allowed to start a
 * foreground service and is stopped as soon as the app returns to the
 * foreground or the idle task finishes.
 */
class IdleKeepAliveService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE)?.trim().orEmpty()
            .ifEmpty { DEFAULT_TITLE }
        val notification = buildNotification(title)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            // The system refused the foreground promotion (for example a
            // background start restriction). Stop instead of staying in a
            // half-started state; the idle task falls back to waiting.
            stopSelf(startId)
            return START_NOT_STICKY
        }
        return START_NOT_STICKY
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            text("空闲任务", "Idle task"),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = text(
                "应用在后台继续加载空闲任务时显示",
                "Shown while the idle task keeps loading in the background",
            )
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(title: String): Notification {
        val open = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION") Notification.Builder(this)
        }
        builder.setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setContentText(
                text("空闲任务在后台运行中", "Idle task is running in the background"),
            )
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
        return builder.build()
    }

    private fun text(zh: String, en: String): String =
        DownloadNotifications.localized(this, zh, en)

    companion object {
        private const val CHANNEL_ID = "idle_keep_alive"
        private const val NOTIFICATION_ID = 3202
        private const val EXTRA_TITLE = "title"
        private const val DEFAULT_TITLE = "Testing..."

        fun start(context: Context, title: String) {
            val intent = Intent(context, IdleKeepAliveService::class.java)
                .putExtra(EXTRA_TITLE, title)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, IdleKeepAliveService::class.java))
        }
    }
}
