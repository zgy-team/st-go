package com.zgyteam.st_go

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

/// 遥控待回复期间的常驻通知前台服务（设计稿 §8.5/§9，渠道 remote_status 低优先级）。
class RemoteForegroundService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: ""
        val avatar = intent?.getStringExtra(EXTRA_AVATAR) ?: ""
        val chat = intent?.getStringExtra(EXTRA_CHAT) ?: ""
        ensureChannel(this)
        val notification = buildNotification(this, text, avatar, chat)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        return START_NOT_STICKY
    }

    companion object {
        const val CHANNEL_ID = "remote_status"
        const val NOTIFICATION_ID = 7001
        const val EXTRA_TEXT = "text"
        const val EXTRA_AVATAR = "avatar"
        const val EXTRA_CHAT = "chat"

        fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(CHANNEL_ID) != null) return
            val channel = NotificationChannel(
                CHANNEL_ID,
                context.getString(R.string.remote_channel_name),
                NotificationManager.IMPORTANCE_LOW,
            )
            channel.description = context.getString(R.string.remote_channel_desc)
            nm.createNotificationChannel(channel)
        }

        @Suppress("DEPRECATION")
        fun buildNotification(
            context: Context,
            text: String,
            avatar: String = "",
            chat: String = "",
        ): Notification {
            val open = buildOpenIntent(context, avatar, chat)
            val intent = if (open != null) {
                PendingIntent.getActivity(
                    context,
                    NOTIFICATION_ID,
                    open,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            } else {
                null
            }
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                Notification.Builder(context)
            }
            builder.setSmallIcon(R.drawable.ic_stat_remote)
                .setContentTitle(context.getString(R.string.remote_notification_title))
                .setContentText(text)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setCategory(Notification.CATEGORY_SERVICE)
            if (intent != null) builder.setContentIntent(intent)
            return builder.build()
        }

        /// 通知点击深链：带着目标角色/聊天回 MainActivity；缺目标时退回普通启动。
        private fun buildOpenIntent(context: Context, avatar: String, chat: String): Intent? {
            if (avatar.isEmpty() || chat.isEmpty()) {
                return context.packageManager.getLaunchIntentForPackage(context.packageName)
            }
            return Intent(context, MainActivity::class.java).apply {
                putExtra(MainActivity.EXTRA_AVATAR, avatar)
                putExtra(MainActivity.EXTRA_CHAT, chat)
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        }
    }
}
