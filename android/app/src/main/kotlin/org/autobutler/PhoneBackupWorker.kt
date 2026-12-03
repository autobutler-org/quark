package org.autobutler

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.pm.ServiceInfo
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.work.CoroutineWorker
import androidx.work.ForegroundInfo
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * One background phone backup run (#4165). Starts a headless Flutter engine
 * at `phoneBackupBackgroundMain` in `main.dart`, which makes the same run the
 * app does and says `finished` when it is over.
 *
 * A run with more than a handful of files to send says so through `progress`,
 * and the worker becomes a `dataSync` foreground service with a progress
 * notification, as Android wants of long work. When Android stops the work
 * early, the run is told to `stop`, and the next one carries on from the
 * ledger.
 */
class PhoneBackupWorker(context: Context, params: WorkerParameters) :
    CoroutineWorker(context, params) {
    private val owner = "wake:$id"
    @Volatile private var foreground = false

    override suspend fun doWork(): Result = coroutineScope {
        val scope = this
        val finished = CompletableDeferred<Unit>()
        lateinit var engine: FlutterEngine
        lateinit var channel: MethodChannel
        withContext(Dispatchers.Main) {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(applicationContext)
            loader.ensureInitializationComplete(applicationContext, null)
            engine = FlutterEngine(applicationContext)
            val messenger = engine.dartExecutor.binaryMessenger
            PhoneChannel.register(messenger, applicationContext)
            channel = PhoneBackupChannel.register(messenger, applicationContext, owner) { call, result ->
                when (call.method) {
                    "progress" -> {
                        val title = call.argument<String>("title") ?: ""
                        val text = call.argument<String>("text") ?: ""
                        val wanted = call.argument<Boolean>("foreground") ?: false
                        // Once foreground, the notification follows the run
                        // to its end.
                        if (wanted || foreground) scope.launch { showProgress(title, text) }
                        result.success(null)
                        true
                    }
                    "finished" -> {
                        finished.complete(Unit)
                        result.success(null)
                        true
                    }
                    else -> false
                }
            }
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "phoneBackupBackgroundMain"),
            )
        }
        try {
            finished.await()
        } finally {
            withContext(NonCancellable + Dispatchers.Main) {
                if (!finished.isCompleted) {
                    channel.invokeMethod("stop", null)
                    withTimeoutOrNull(STOP_GRACE_MS) { finished.await() }
                }
                engine.destroy()
                // The engine's isolate is gone, whatever it was doing.
                PhoneBackupLock.release(owner)
            }
        }
        // Whatever the run did, the next wake carries on from the ledger.
        Result.success()
    }

    private suspend fun showProgress(title: String, text: String) {
        val manager = applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, title, NotificationManager.IMPORTANCE_LOW),
            )
        }
        val launch = applicationContext.packageManager.getLaunchIntentForPackage(applicationContext.packageName)
        val notification = NotificationCompat.Builder(applicationContext, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle(title)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .apply {
                if (launch != null) {
                    setContentIntent(
                        PendingIntent.getActivity(applicationContext, 0, launch, PendingIntent.FLAG_IMMUTABLE),
                    )
                }
            }
            .build()
        val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ForegroundInfo(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            ForegroundInfo(NOTIFICATION_ID, notification)
        }
        try {
            setForeground(info)
            foreground = true
        } catch (e: Exception) {
            // Android 12 and later refuse a foreground service started from
            // the background in some states. The run goes on as ordinary
            // work, and if Android stops it the next wake carries on.
            Log.w(TAG, "No foreground service for this run", e)
        }
    }

    private companion object {
        const val TAG = "PhoneBackupWorker"
        const val CHANNEL_ID = "phone_backup"
        const val NOTIFICATION_ID = 4165
        const val STOP_GRACE_MS = 10_000L
    }
}
