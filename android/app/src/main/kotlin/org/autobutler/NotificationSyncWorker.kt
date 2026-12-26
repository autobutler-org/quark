package org.autobutler

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * One periodic background notification sync wake (#5524). Delegates to
 * [NotificationSyncBackground], which reuses the app's Flutter engine when open
 * or starts a short-lived headless engine running `notificationSyncBackgroundMain`.
 */
class NotificationSyncWorker(context: Context, params: WorkerParameters) :
    CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val wake = withContext(Dispatchers.Main) {
            NotificationSyncBackground.start(applicationContext)
        }
        try {
            withTimeoutOrNull(WAKE_TIMEOUT_MS) { wake.done.await() }
        } finally {
            withContext(NonCancellable + Dispatchers.Main) {
                if (!wake.done.isCompleted) {
                    NotificationSyncBackground.stop(wake)
                    withTimeoutOrNull(STOP_GRACE_MS) { wake.done.await() }
                    NotificationSyncBackground.finished(wake, false)
                }
            }
        }
        return Result.success()
    }

    private companion object {
        const val WAKE_TIMEOUT_MS = 45_000L
        const val STOP_GRACE_MS = 5_000L
    }
}
