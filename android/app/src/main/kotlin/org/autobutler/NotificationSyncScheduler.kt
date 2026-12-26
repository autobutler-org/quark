package org.autobutler

import android.content.Context
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import java.util.concurrent.TimeUnit

/**
 * Schedules or cancels the lightweight 15-minute WorkManager notification sync
 * (#5524). Uses only Android's built-in WorkManager with zero Google Services.
 */
object NotificationSyncScheduler {
    private const val PERIODIC_WORK = "org.autobutler.quark.notification_sync.periodic"
    private const val INTERVAL_MINUTES = 15L

    /** Schedules periodic background notification sync whenever a network is available. */
    fun schedule(context: Context) {
        val constraints = Constraints.Builder()
            .setRequiredNetworkType(NetworkType.CONNECTED)
            .build()
        val periodic = PeriodicWorkRequestBuilder<NotificationSyncWorker>(
            INTERVAL_MINUTES,
            TimeUnit.MINUTES,
        )
            .setConstraints(constraints)
            .build()
        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            PERIODIC_WORK,
            ExistingPeriodicWorkPolicy.UPDATE,
            periodic,
        )
    }

    /** Cancels periodic background notification sync (such as on sign-out). */
    fun cancel(context: Context) {
        WorkManager.getInstance(context).cancelUniqueWork(PERIODIC_WORK)
    }
}
