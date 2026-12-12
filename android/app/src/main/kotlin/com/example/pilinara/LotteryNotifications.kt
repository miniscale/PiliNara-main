package com.example.pilinara

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** No permission prompt or background work: the Dart UI owns explicit opt-in. */
class LotteryNotifications(private val context: Activity, private val smallIcon: Int) {
    companion object {
        private const val CHANNEL_ID = "lottery_assistant_events"
        private const val NOTIFICATION_ID = 7301
    }

    private val manager: NotificationManager
        get() = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun status(): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            return "denied"
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && !manager.areNotificationsEnabled()) return "denied"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            manager.getNotificationChannel(CHANNEL_ID)?.importance == NotificationManager.IMPORTANCE_NONE) return "denied"
        return "ready"
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "lotteryNotificationStatus" -> result.success(status())
                "lotteryNotificationShow" -> {
                    val title = call.argument<String>("title")
                    val body = call.argument<String>("body")
                    val tag = call.argument<String>("key")
                    if (title.isNullOrBlank() || title.length > 200 || body == null || body.length > 2000 ||
                        tag.isNullOrBlank() || tag.length > 250) {
                        result.error("invalid-reminder", "Invalid reminder content", null)
                        return
                    }
                    if (context.isFinishing || context.isDestroyed || !context.hasWindowFocus()) {
                        result.success("cancelled")
                        return
                    }
                    if (status() != "ready") {
                        result.success("denied")
                        return
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        manager.createNotificationChannel(NotificationChannel(CHANNEL_ID, "抽奖助手提醒", NotificationManager.IMPORTANCE_DEFAULT))
                    }
                    val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        Notification.Builder(context, CHANNEL_ID)
                    } else {
                        @Suppress("DEPRECATION")
                        Notification.Builder(context)
                    }
                    builder.setSmallIcon(smallIcon)
                        .setContentTitle(title).setContentText(body)
                        .setStyle(Notification.BigTextStyle().bigText(body))
                        .setAutoCancel(true).setOnlyAlertOnce(true)
                        .setVisibility(Notification.VISIBILITY_PRIVATE)
                    // Open the app only. A notification tap must never submit a
                    // lottery, follow an account or trigger any paid operation.
                    context.packageManager.getLaunchIntentForPackage(context.packageName)?.let { intent ->
                        intent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        builder.setContentIntent(PendingIntent.getActivity(context, 7301, intent,
                            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
                    }
                    manager.notify(tag, NOTIFICATION_ID, builder.build())
                    result.success("accepted")
                }
                else -> result.notImplemented()
            }
        } catch (_: SecurityException) {
            result.success("denied")
        } catch (_: Exception) {
            result.error("notification-failed", "System notification request failed", null)
        }
    }
}
