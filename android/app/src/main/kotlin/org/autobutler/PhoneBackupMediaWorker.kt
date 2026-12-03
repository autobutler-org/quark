package org.autobutler

import android.content.Context
import androidx.work.Worker
import androidx.work.WorkerParameters

/**
 * Wakes when a photo or video lands in MediaStore (#4165): queues a backup
 * run under the backup's constraints and arms the next trigger. It starts no
 * engine itself, so a burst of new photos costs one run.
 */
class PhoneBackupMediaWorker(context: Context, params: WorkerParameters) :
    Worker(context, params) {
    override fun doWork(): Result {
        val wifiOnly = inputData.getBoolean(PhoneBackupScheduler.WIFI_ONLY, true)
        val chargingOnly = inputData.getBoolean(PhoneBackupScheduler.CHARGING_ONLY, false)
        PhoneBackupScheduler.enqueueRun(applicationContext, wifiOnly, chargingOnly)
        PhoneBackupScheduler.rearmMediaTrigger(applicationContext, wifiOnly, chargingOnly)
        return Result.success()
    }
}
