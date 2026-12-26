package org.autobutler

import android.Manifest
import android.app.Activity
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/**
 * The phone's own scheduled alerts (#4852), on the
 * `org.autobutler.quark/local_alerts` channel: `schedule`, `cancel`,
 * `areAllowed` and `requestPermission`. No cloud service and no plugin: an
 * alarm per alert, and [LocalAlertReceiver] shows it when the alarm goes off.
 * `showChat` shows a chat alert at once instead (#2427), with no alarm.
 *
 * Android forgets alarms on a restart, so each alert is also kept in shared
 * preferences until it shows, and [LocalAlertRestoreReceiver] sets them
 * again after a restart or an app update. One the phone missed while it was
 * off shows as soon as it is back, unless it is more than [STALE_MS] old.
 *
 * An exact alarm when the phone allows the app them; otherwise one Android
 * may hold back a few minutes, never early. A tap opens the alert's
 * `quark://app/...` link in [MainActivity], which go_router routes by its
 * path, as it does the connect QR code (#2345).
 */
object LocalAlertsChannel {
    private const val CHANNEL = "org.autobutler.quark/local_alerts"
    private const val PREFS = "org.autobutler.quark.local_alerts"
    private const val NOTIFICATION_CHANNEL = "calendar"
    private const val CHAT_NOTIFICATION_CHANNEL = "chat"
    private const val BELL_NOTIFICATION_CHANNEL = "notifications"
    private const val BACKUP_REMINDER_NOTIFICATION_CHANNEL = "phone_backup_reminders"
    private const val PERMISSION_REQUEST = 4852
    private const val STALE_MS = 12 * 60 * 60 * 1000L
    internal const val EXTRA_ID = "id"

    private var pendingPermission: MethodChannel.Result? = null

    fun register(messenger: BinaryMessenger, activity: Activity) {
        val context = activity.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            handleCall(call, result, context, activity)
        }
    }

    /** Registers the channel on a headless background Flutter engine (#5524). */
    fun registerHeadless(messenger: BinaryMessenger, context: Context) {
        val appContext = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            handleCall(call, result, appContext, activity = null)
        }
    }

    private fun handleCall(
        call: MethodCall,
        result: MethodChannel.Result,
        context: Context,
        activity: Activity?,
    ) {
        when (call.method) {
            "areAllowed" -> result.success(areAllowed(context))
            "requestPermission" -> {
                if (activity != null) {
                    requestPermission(activity, result)
                } else {
                    result.success(areAllowed(context))
                }
            }
            "showChat" -> {
                post(
                    context,
                    call.argument<Number>("id")!!.toInt(),
                    alertOf(call),
                    CHAT_NOTIFICATION_CHANNEL,
                    "Chat",
                    NotificationCompat.CATEGORY_MESSAGE,
                )
                result.success(null)
            }
            "showNotification" -> {
                post(
                    context,
                    call.argument<Number>("id")!!.toInt(),
                    alertOf(call),
                    BELL_NOTIFICATION_CHANNEL,
                    "Notifications",
                    NotificationCompat.CATEGORY_STATUS,
                )
                result.success(null)
            }
            "schedule" -> {
                val id = call.argument<Number>("id")!!.toInt()
                val at = call.argument<Number>("at")!!.toLong()
                val alert = alertOf(call).put("at", at).put("channel", call.argument<String>("channel") ?: "")
                prefs(context).edit().putString(id.toString(), alert.toString()).apply()
                arm(context, id, at)
                result.success(null)
            }
            "cancel" -> {
                val id = call.argument<Number>("id")!!.toInt()
                prefs(context).edit().remove(id.toString()).apply()
                alarms(context).cancel(alarmIntent(context, id))
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun alertOf(call: MethodCall) = JSONObject()
        .put("title", call.argument<String>("title") ?: "")
        .put("body", call.argument<String>("body") ?: "")
        .put("link", call.argument<String>("link") ?: "")

    /** Answers a [requestPermission] with what the person chose. */
    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != PERMISSION_REQUEST) return false
        val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        pendingPermission?.success(granted)
        pendingPermission = null
        return true
    }

    // Android 13 and later ask once; before that, alerts are allowed unless
    // turned off in the phone's settings, which only the person can undo.
    private fun requestPermission(activity: Activity, result: MethodChannel.Result) {
        if (areAllowed(activity) || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(areAllowed(activity))
            return
        }
        pendingPermission?.success(false)
        pendingPermission = result
        activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), PERMISSION_REQUEST)
    }

    private fun areAllowed(context: Context) = NotificationManagerCompat.from(context).areNotificationsEnabled()

    private fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun alarms(context: Context) = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

    private fun alarmIntent(context: Context, id: Int): PendingIntent = PendingIntent.getBroadcast(
        context,
        id,
        Intent(context, LocalAlertReceiver::class.java).putExtra(EXTRA_ID, id),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun arm(context: Context, id: Int, at: Long) {
        val manager = alarms(context)
        val intent = alarmIntent(context, id)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !manager.canScheduleExactAlarms()) {
            manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent)
        } else {
            manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, intent)
        }
    }

    /** Sets every kept alert's alarm again, after a restart or an update. */
    fun restore(context: Context) {
        val store = prefs(context)
        val now = System.currentTimeMillis()
        for ((key, value) in store.all) {
            val id = key.toIntOrNull()
            val at = (value as? String)?.let { JSONObject(it).optLong("at") }
            if (id == null || at == null || at < now - STALE_MS) {
                store.edit().remove(key).apply()
                continue
            }
            arm(context, id, maxOf(at, now))
        }
    }

    /** Shows the kept alert [id], once. */
    fun show(context: Context, id: Int) {
        val store = prefs(context)
        val alert = store.getString(id.toString(), null)?.let { JSONObject(it) } ?: return
        store.edit().remove(id.toString()).apply()
        val (channel, name) = when (alert.optString("channel")) {
            "phoneBackup" -> BACKUP_REMINDER_NOTIFICATION_CHANNEL to "Phone backup reminders"
            else -> NOTIFICATION_CHANNEL to "Calendar"
        }
        post(context, id, alert, channel, name, NotificationCompat.CATEGORY_REMINDER)
    }

    /** Puts [alert] in the notification shade now, in place of any with its [id]. */
    private fun post(
        context: Context,
        id: Int,
        alert: JSONObject,
        channel: String,
        channelName: String,
        category: String,
    ) {
        if (!areAllowed(context)) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(channel, channelName, NotificationManager.IMPORTANCE_DEFAULT),
            )
        }
        val open = Intent(context, MainActivity::class.java)
            .setAction(Intent.ACTION_VIEW)
            .setData(Uri.parse(alert.optString("link")))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val body = alert.optString("body")
        val notification = NotificationCompat.Builder(context, channel)
            .setSmallIcon(android.R.drawable.ic_popup_reminder)
            .setContentTitle(alert.optString("title"))
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setCategory(category)
            .setAutoCancel(true)
            .setContentIntent(
                PendingIntent.getActivity(
                    context,
                    id,
                    open,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
            .build()
        manager.notify(id, notification)
    }
}

/** Shows an alert when its alarm goes off (#4852). */
class LocalAlertReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra(LocalAlertsChannel.EXTRA_ID, -1)
        if (id != -1) LocalAlertsChannel.show(context, id)
    }
}

/** Sets the kept alerts again once the phone restarts or the app updates. */
class LocalAlertRestoreReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED ||
            intent.action == Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            LocalAlertsChannel.restore(context)
        }
    }
}
