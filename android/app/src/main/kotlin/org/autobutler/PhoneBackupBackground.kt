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
 * Phone backup while Quark is closed on Android (#4165), the counterpart of
 * `PhoneBackupBackground.swift` (#4164) on the same channel.
 *
 * WorkManager starts a [PhoneBackupWorker] for each wake, and the wake goes to
 * whichever Dart side has said it is `ready` on the
 * `org.autobutler.quark/phone_backup` channel: the app's own engine when it is
 * alive, or else an engine with no view started for the wake, running
 * `phoneBackupBackgroundMain`. Dart answers a wake once its run is over. When
 * the app's engine says it is ready, an engine started for a wake is told to
 * `stop`. Dart's `progress` reaches the worker, which shows the notification
 * a long run needs.
 *
 * Everything here runs on the main thread.
 */
object PhoneBackupBackground {
    private const val CHANNEL = "org.autobutler.quark/phone_backup"
    private const val ENTRYPOINT = "phoneBackupBackgroundMain"

    /** One wake WorkManager handed over, answered exactly once. */
    class Wake(val worker: PhoneBackupWorker) {
        val done = CompletableDeferred<Boolean>()

        /** The channel the wake went to, null while it waits for one. */
        var sentTo: MethodChannel? = null
    }

    /** The channel whose Dart side said it is ready, the app's own first. */
    private var ready: MethodChannel? = null
    private var readyIsApp = false
    private var appChannel: MethodChannel? = null
    private var headless: FlutterEngine? = null
    private var headlessChannel: MethodChannel? = null

    /** Wakes handed over and not yet answered. */
    private val wakes = mutableListOf<Wake>()

    /** Wakes not yet sent, waiting for Dart to say it is ready. */
    private val queued = mutableListOf<Wake>()

    /**
     * Listens on [messenger]'s channel. [isApp] is the app's own engine, which
     * also asks for the notification permission with [requestNotifications].
     */
    fun attach(
        messenger: BinaryMessenger,
        context: Context,
        isApp: Boolean,
        requestNotifications: () -> Unit = {},
    ): MethodChannel {
        val appContext = context.applicationContext
        // The app's engine outlives its activity while music plays (#4802), so
        // an activity made again on it keeps the channel wakes went out on.
        val channel = (if (isApp) appChannel else null) ?: MethodChannel(messenger, CHANNEL)
        channel.setMethodCallHandler { call, result ->
            handle(call, result, channel, appContext, isApp, requestNotifications)
        }
        if (isApp) appChannel = channel
        return channel
    }

    /** The app's engine is going away: whatever it was running never answers. */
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
        requestNotifications: () -> Unit,
    ) {
        when (call.method) {
            "ready" -> {
                if (isApp) {
                    // The app is open: it runs backup itself, so the engine a
                    // wake started stops before its next file and goes away.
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
                    PhoneBackupScheduler.schedule(
                        context,
                        wifiOnly = call.argument<Boolean>("wifiOnly") ?: true,
                        chargingOnly = call.argument<Boolean>("chargingOnly") ?: false,
                    )
                } else {
                    PhoneBackupScheduler.cancel(context)
                }
                result.success(null)
            }
            "progress" -> {
                val title = call.argument<String>("title") ?: ""
                val text = call.argument<String>("text") ?: ""
                val foreground = call.argument<Boolean>("foreground") ?: false
                wakes.forEach { it.worker.showProgress(title, text, foreground) }
                result.success(null)
            }
            "requestNotifications" -> {
                requestNotifications()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Hands a wake to Dart, starting an engine for it when none is ready. */
    fun start(context: Context, worker: PhoneBackupWorker): Wake {
        val wake = Wake(worker)
        wakes.add(wake)
        queued.add(wake)
        if (ready == null && headless == null) startHeadless(context)
        flush()
        return wake
    }

    /** WorkManager is taking the time back: Dart wraps up before its next file. */
    fun stop(wake: Wake) {
        if (queued.remove(wake)) {
            // Dart never got it.
            finished(wake, false)
        } else {
            wake.sentTo?.invokeMethod("stop", null)
        }
    }

    /** Answers [wake], and lets an engine started for wakes go once none is left. */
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
                "processing",
                object : MethodChannel.Result {
                    override fun success(answer: Any?) = finished(wake, answer as? Boolean ?: false)

                    override fun error(code: String, message: String?, details: Any?) = finished(wake, false)

                    override fun notImplemented() = finished(wake, false)
                },
            )
        }
    }

    /** Starts an engine with no view for a wake that came while the app's own is not running. */
    private fun startHeadless(context: Context) {
        val appContext = context.applicationContext
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(appContext)
        loader.ensureInitializationComplete(appContext, null)
        // Plugins register themselves with the engine as it is built.
        val engine = FlutterEngine(appContext)
        val messenger = engine.dartExecutor.binaryMessenger
        PhoneChannel.register(messenger, appContext)
        headlessChannel = attach(messenger, appContext, isApp = false)
        headless = engine
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRYPOINT),
        )
    }
}
