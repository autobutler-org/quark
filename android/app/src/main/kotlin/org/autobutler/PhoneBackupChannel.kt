package org.autobutler

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The `org.autobutler.quark/phone_backup` channel (#4165), registered in
 * every engine that runs phone backup. Both answer the lock and the schedule;
 * [extra] answers what only that engine does and returns false for anything
 * it does not know.
 */
object PhoneBackupChannel {
    const val NAME = "org.autobutler.quark/phone_backup"

    fun register(
        messenger: BinaryMessenger,
        context: Context,
        owner: String,
        extra: (MethodCall, MethodChannel.Result) -> Boolean,
    ): MethodChannel {
        val appContext = context.applicationContext
        val channel = MethodChannel(messenger, NAME)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "tryLock" -> result.success(PhoneBackupLock.tryAcquire(owner))
                "unlock" -> {
                    PhoneBackupLock.release(owner)
                    result.success(null)
                }
                "schedule" -> {
                    PhoneBackupScheduler.schedule(
                        appContext,
                        wifiOnly = call.argument<Boolean>("wifiOnly") ?: true,
                        chargingOnly = call.argument<Boolean>("chargingOnly") ?: false,
                    )
                    result.success(null)
                }
                "cancel" -> {
                    PhoneBackupScheduler.cancel(appContext)
                    result.success(null)
                }
                else -> if (!extra(call, result)) result.notImplemented()
            }
        }
        return channel
    }
}
