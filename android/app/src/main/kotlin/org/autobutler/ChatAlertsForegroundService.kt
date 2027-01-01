package org.autobutler

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Coordinates the opt-in zero-Google instant chat foreground service on Android
 * (#5525) over `org.autobutler.quark/chat_foreground`.
 *
 * While [MainActivity]'s own Flutter engine is alive, it handles live chat
 * alerts itself and any headless service engine stays stopped so only one
 * `/api/v1/events` WebSocket stays open. When the app UI closes while opted in,
 * [ChatAlertsForegroundService] starts a headless Flutter engine running
 * `chatAlertsForegroundMain` behind a quiet ongoing status notification.
 */
object ChatAlertsForegroundBridge {
    private const val CHANNEL = "org.autobutler.quark/chat_foreground"
    private const val PREFS = "org.autobutler.quark.chat_foreground"
    private const val KEY_ENABLED = "enabled"
    private const val ENTRYPOINT = "chatAlertsForegroundMain"

    private var appContext: Context? = null
    private var appAlive = false
    private var headless: FlutterEngine? = null
    private var headlessChannel: MethodChannel? = null

    /** Returns whether the user opted into instant background chat alerts. */
    fun isEnabled(context: Context): Boolean =
        context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getBoolean(KEY_ENABLED, false)

    /** Persists the opt-in preference and starts or stops the service. */
    fun setEnabled(context: Context, enabled: Boolean) {
        val ctx = context.applicationContext
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_ENABLED, enabled)
            .apply()
        if (enabled) {
            startService(ctx)
        } else {
            stopHeadless()
            ctx.stopService(Intent(ctx, ChatAlertsForegroundService::class.java))
        }
    }

    /**
     * Registers the opt-in channel on [messenger] without marking the main UI
     * alive or stopping [ChatAlertsForegroundService]'s own headless engine.
     */
    fun registerHeadless(messenger: BinaryMessenger, context: Context): MethodChannel {
        val ctx = context.applicationContext
        return MethodChannel(messenger, CHANNEL).also { channel ->
            channel.setMethodCallHandler { call, result ->
                handle(call, result, ctx)
            }
        }
    }

    /** Attaches the channel on the app's own Flutter engine. */
    fun attachApp(messenger: BinaryMessenger, context: Context) {
        val ctx = context.applicationContext
        appContext = ctx
        appAlive = true
        // The main UI engine handles live chat alerts while open.
        stopHeadless()
        registerHeadless(messenger, ctx)
        if (isEnabled(ctx)) {
            startService(ctx)
        }
    }

    /** Called when the app's Flutter engine is being destroyed. */
    fun detachApp() {
        appAlive = false
        val ctx = appContext ?: return
        if (isEnabled(ctx)) {
            startService(ctx)
        }
    }

    /** Called by [ChatAlertsForegroundService] when active. */
    internal fun ensureHeadlessIfNeeded(context: Context) {
        val ctx = context.applicationContext
        if (appAlive || !isEnabled(ctx) || headless != null) return
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(ctx)
        loader.ensureInitializationComplete(ctx, null)
        val engine = FlutterEngine(ctx)
        val messenger = engine.dartExecutor.binaryMessenger
        PhoneChannel.register(messenger, ctx)
        LocalAlertsChannel.registerHeadless(messenger, ctx)
        val channel = registerHeadless(messenger, ctx)
        headless = engine
        headlessChannel = channel
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRYPOINT),
        )
    }

    /** Stops and destroys any headless chat alerts engine. */
    internal fun stopHeadless() {
        val engine = headless ?: return
        headlessChannel?.invokeMethod("stop", null)
        headless = null
        headlessChannel = null
        engine.destroy()
    }

    internal fun startService(context: Context) {
        val ctx = context.applicationContext
        val intent = Intent(ctx, ChatAlertsForegroundService::class.java)
        try {
            ContextCompat.startForegroundService(ctx, intent)
        } catch (e: Exception) {
            Log.w("ChatAlertsForeground", "Could not start foreground service", e)
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result, context: Context) {
        when (call.method) {
            "isEnabled" -> result.success(isEnabled(context))
            "setEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                setEnabled(context, enabled)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}

/**
 * Zero-Google Android foreground service (`remoteMessaging`) that keeps chat
 * alerts immediate while Quark is closed (#5525).
 */
class ChatAlertsForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!ChatAlertsForegroundBridge.isEnabled(applicationContext)) {
            ChatAlertsForegroundBridge.stopHeadless()
            stopSelf()
            return START_NOT_STICKY
        }
        promoteToForeground()
        ChatAlertsForegroundBridge.ensureHeadlessIfNeeded(applicationContext)
        return START_STICKY
    }

    override fun onDestroy() {
        ChatAlertsForegroundBridge.stopHeadless()
        super.onDestroy()
    }

    private fun promoteToForeground() {
        val notification = buildNotification()
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING
        } else {
            0
        }
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, type)
        } catch (e: Exception) {
            Log.w(TAG, "Failed to enter foreground", e)
            stopSelf()
        }
    }

    private fun buildNotification(): Notification {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Background chat",
                NotificationManager.IMPORTANCE_MIN,
            ).apply {
                setShowBadge(false)
            }
            manager.createNotificationChannel(channel)
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_dialog_email)
            .setContentTitle("Quark")
            .setContentText("Listening for chat messages")
            .setOngoing(true)
            .setSilent(true)
            .setShowWhen(false)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .apply {
                if (launch != null) {
                    setContentIntent(
                        PendingIntent.getActivity(
                            this@ChatAlertsForegroundService,
                            0,
                            launch,
                            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                        ),
                    )
                }
            }
            .build()
    }

    private companion object {
        const val TAG = "ChatAlertsForeground"
        const val CHANNEL_ID = "chat_foreground"
        const val NOTIFICATION_ID = 5525
    }
}

/** Restarts [ChatAlertsForegroundService] after boot or app update if opted in. */
class ChatAlertsBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED ||
            intent.action == Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            if (ChatAlertsForegroundBridge.isEnabled(context)) {
                ChatAlertsForegroundBridge.startService(context)
            }
        }
    }
}
