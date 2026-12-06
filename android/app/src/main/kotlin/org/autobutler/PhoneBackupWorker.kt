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
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * One background phone backup wake (#4165). Hands the wake to
 * [PhoneBackupBackground], which runs it in the app's engine or one started
 * for it, and waits for Dart's answer.
 *
 * A run with more than a handful of files to send says so through `progress`,
 * and the worker becomes a `dataSync` foreground service with a progress
 * notification, as Android wants of long work. When Android stops the work
 * early, the run is told to `stop`, and the next one carries on from the
 * ledger.
 */
class PhoneBackupWorker(context: Context, params: WorkerParameters) :
    CoroutineWorker(context, params) {
    @Volatile private var foreground = false

    override suspend fun doWork(): Result {
        val wake = withContext(Dispatchers.Main) {
            PhoneBackupBackground.start(applicationContext, this@PhoneBackupWorker)
        }
        try {
            wake.done.await()
        } finally {
            withContext(NonCancellable + Dispatchers.Main) {
                if (!wake.done.isCompleted) {
                    PhoneBackupBackground.stop(wake)
                    withTimeoutOrNull(STOP_GRACE_MS) { wake.done.await() }
                    PhoneBackupBackground.finished(wake, false)
                }
            }
        }
        // Whatever the run did, the next wake carries on from the ledger.
        return Result.success()
    }

    /**
     * Shows how the run is going. [wanted] asks for the foreground service;
     * once the worker has it, the notification follows the run to its end.
     */
    fun showProgress(title: String, text: String, wanted: Boolean) {
        if (!wanted && !foreground) return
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
            val started = setForegroundAsync(info)
            started.addListener({
                try {
                    started.get()
                    foreground = true
                } catch (e: Exception) {
                    refused(e)
                }
            }, Runnable::run)
        } catch (e: IllegalStateException) {
            refused(e)
        }
    }

    // Android 12 and later refuse a foreground service started from the
    // background in some states. The run goes on as ordinary work, and if
    // Android stops it the next wake carries on.
    private fun refused(e: Exception) = Log.w(TAG, "No foreground service for this run", e)

    private companion object {
        const val TAG = "PhoneBackupWorker"
        const val CHANNEL_ID = "phone_backup"
        const val NOTIFICATION_ID = 4165
        const val STOP_GRACE_MS = 10_000L
    }
}
