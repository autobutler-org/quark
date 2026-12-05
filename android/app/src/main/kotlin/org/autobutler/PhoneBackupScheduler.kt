package org.autobutler

import android.content.Context
import android.provider.MediaStore
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequest
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.workDataOf
import java.util.concurrent.TimeUnit

/**
 * When Android wakes the app to back up the phone's photos (#4165): about
 * every hour, and soon after a new photo or video lands in MediaStore. Both
 * wait for an unmetered network when Wi-Fi only is on and for a charger when
 * Only while charging is on. The Dart side asks again each time the settings
 * load or change, through `schedule` on the phone backup channel.
 */
object PhoneBackupScheduler {
    private const val PERIODIC = "phone_backup_periodic"
    private const val MEDIA = "phone_backup_media"
    private const val RUN = "phone_backup_run"
    private const val PREFS = "phone_backup_schedule"
    private const val SPEC = "spec"
    const val WIFI_ONLY = "wifiOnly"
    const val CHARGING_ONLY = "chargingOnly"

    /** Schedules both wakes, replacing them only when the constraints changed. */
    fun schedule(context: Context, wifiOnly: Boolean, chargingOnly: Boolean) {
        val manager = WorkManager.getInstance(context)
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val spec = "$wifiOnly,$chargingOnly"
        val changed = prefs.getString(SPEC, null) != spec
        manager.enqueueUniquePeriodicWork(
            PERIODIC,
            if (changed) ExistingPeriodicWorkPolicy.UPDATE else ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<PhoneBackupWorker>(1, TimeUnit.HOURS)
                .setConstraints(constraints(wifiOnly, chargingOnly))
                .build(),
        )
        manager.enqueueUniqueWork(
            MEDIA,
            if (changed) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP,
            mediaTrigger(wifiOnly, chargingOnly),
        )
        prefs.edit().putString(SPEC, spec).apply()
    }

    /** Cancels every wake: backup is off, or nobody is signed in. */
    fun cancel(context: Context) {
        val manager = WorkManager.getInstance(context)
        listOf(PERIODIC, MEDIA, RUN).forEach(manager::cancelUniqueWork)
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove(SPEC).apply()
    }

    /** Queues one run under the constraints, unless one is already queued. */
    fun enqueueRun(context: Context, wifiOnly: Boolean, chargingOnly: Boolean) {
        WorkManager.getInstance(context).enqueueUniqueWork(
            RUN,
            ExistingWorkPolicy.KEEP,
            OneTimeWorkRequestBuilder<PhoneBackupWorker>()
                .setConstraints(constraints(wifiOnly, chargingOnly))
                .build(),
        )
    }

    /**
     * A content-URI trigger fires once, so the media worker arms the next
     * one behind itself: appended, it waits for this one to finish and then
     * for the next change in MediaStore.
     */
    fun rearmMediaTrigger(context: Context, wifiOnly: Boolean, chargingOnly: Boolean) {
        WorkManager.getInstance(context).enqueueUniqueWork(
            MEDIA,
            ExistingWorkPolicy.APPEND_OR_REPLACE,
            mediaTrigger(wifiOnly, chargingOnly),
        )
    }

    private fun constraints(wifiOnly: Boolean, chargingOnly: Boolean) =
        Constraints.Builder()
            .setRequiredNetworkType(if (wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED)
            .setRequiresCharging(chargingOnly)
            .build()

    // A burst of photos settles for a minute before the run is queued, and
    // never waits more than five.
    private fun mediaTrigger(wifiOnly: Boolean, chargingOnly: Boolean): OneTimeWorkRequest =
        OneTimeWorkRequestBuilder<PhoneBackupMediaWorker>()
            .setConstraints(
                Constraints.Builder()
                    .addContentUriTrigger(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true)
                    .addContentUriTrigger(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true)
                    .setTriggerContentUpdateDelay(1, TimeUnit.MINUTES)
                    .setTriggerContentMaxDelay(5, TimeUnit.MINUTES)
                    .build(),
            )
            .setInputData(workDataOf(WIFI_ONLY to wifiOnly, CHARGING_ONLY to chargingOnly))
            .build()
}
