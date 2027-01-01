package org.autobutler

import android.content.Context
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CompletableDeferred

/**
 * Periodic background notification sync on Android (#5524), the counterpart of
 * `NotificationSyncBackground` in `AppDelegate.swift` on channel
 * `org.autobutler.quark/notification_sync`.
 *
 * Everything here runs on the main thread.
 */
object NotificationSyncBackground {
    private const val CHANNEL = "org.autobutler.quark/notification_sync"
    private const val ENTRYPOINT = "notificationSyncBackgroundMain"

    /** One WorkManager wake answered exactly once by Dart. */
    class Wake {
        val done = CompletableDeferred<Boolean>()
        var sentTo: MethodChannel? = null
    }

    private var ready: MethodChannel? = null
    private var readyIsApp = false
    private var appChannel: MethodChannel? = null
    private var headless: FlutterEngine? = null
    private var headlessChannel: MethodChannel? = null

    private val wakes = mutableListOf<Wake>()
    private val queued = mutableListOf<Wake>()

    /** Attaches the notification sync channel to [messenger]. */
    fun attach(
        messenger: BinaryMessenger,
        context: Context,
        isApp: Boolean,
    ): MethodChannel {
        val appContext = context.applicationContext
        val channel = (if (isApp) appChannel else null) ?: MethodChannel(messenger, CHANNEL)
        channel.setMethodCallHandler { call, result ->
            handle(call, result, channel, appContext, isApp)
        }
        if (isApp) appChannel = channel
        return channel
    }

    /** Detaches the app engine when it is destroyed. */
    fun detachApp() {
        val channel = appChannel ?: return
        appChannel = null
        if (ready === channel) {
            ready = null
            readyIsApp = false
        }
        wakes.filter { it.sentTo === channel }.forEach { finished(it, false) }
    }

    private fun handle(
        call: MethodCall,
        result: MethodChannel.Result,
        channel: MethodChannel,
        context: Context,
        isApp: Boolean,
    ) {
        when (call.method) {
            "ready" -> {
                if (isApp) {
                    if (!readyIsApp) headlessChannel?.invokeMethod("stop", null)
                    ready = channel
                    readyIsApp = true
                } else if (!readyIsApp) {
                    ready = channel
                }
                result.success(null)
                flush()
            }
            "schedule" -> {
                if (call.argument<Boolean>("enabled") == true) {
                    NotificationSyncScheduler.schedule(context)
                } else {
                    NotificationSyncScheduler.cancel(context)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Hands a WorkManager wake to Dart, starting a headless engine if needed. */
    fun start(context: Context): Wake {
        val wake = Wake()
        wakes.add(wake)
        queued.add(wake)
        if (ready == null && headless == null) startHeadless(context)
        flush()
        return wake
    }

    /** Signals Dart to stop early when WorkManager reclaims time. */
    fun stop(wake: Wake) {
        if (queued.remove(wake)) {
            finished(wake, false)
        } else {
            wake.sentTo?.invokeMethod("stop", null)
        }
    }

    /** Completes [wake] and tears down the headless engine once idle. */
    fun finished(wake: Wake, success: Boolean) {
        wake.done.complete(success)
        wakes.remove(wake)
        queued.remove(wake)
        val engine = headless ?: return
        if (wakes.isNotEmpty()) return
        if (!readyIsApp) ready = null
        headless = null
        headlessChannel = null
        engine.destroy()
    }

    private fun flush() {
        val channel = ready ?: return
        val sending = queued.toList()
        queued.clear()
        for (wake in sending) {
            wake.sentTo = channel
            channel.invokeMethod(
                "wake",
                null,
                object : MethodChannel.Result {
                    override fun success(answer: Any?) = finished(wake, answer as? Boolean ?: false)

                    override fun error(code: String, message: String?, details: Any?) = finished(wake, false)

                    override fun notImplemented() = finished(wake, false)
                },
            )
        }
    }

    private fun startHeadless(context: Context) {
        val appContext = context.applicationContext
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(appContext)
        loader.ensureInitializationComplete(appContext, null)
        val engine = FlutterEngine(appContext)
        val messenger = engine.dartExecutor.binaryMessenger
        PhoneChannel.register(messenger, appContext)
        LocalAlertsChannel.registerHeadless(messenger, appContext)
        ChatAlertsForegroundBridge.registerHeadless(messenger, appContext)
        headlessChannel = attach(messenger, appContext, isApp = false)
        headless = engine
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRYPOINT),
        )
    }
}
