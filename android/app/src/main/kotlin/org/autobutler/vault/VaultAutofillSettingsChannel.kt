package org.autobutler.vault

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.view.autofill.AutofillManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Platform channel (`org.autobutler/vault_autofill_settings`) letting the
 * Flutter Settings screen check whether Quark is Android's current autofill
 * service and open Android's system autofill chooser (#3600).
 */
object VaultAutofillSettingsChannel {
    const val CHANNEL = "org.autobutler/vault_autofill_settings"

    private var activityRef: WeakReference<Activity>? = null

    fun register(messenger: BinaryMessenger, activity: Activity) {
        activityRef = WeakReference(activity)
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            handle(call, result)
        }
    }

    fun detach() {
        activityRef = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val activity = activityRef?.get()
        if (activity == null || activity.isFinishing || activity.isDestroyed) {
            when (call.method) {
                "isSupported", "isEnabled", "openSettings" -> result.success(false)
                else -> result.notImplemented()
            }
            return
        }

        when (call.method) {
            "isSupported" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                    result.success(false)
                    return
                }
                val manager = activity.getSystemService(AutofillManager::class.java)
                result.success(manager?.isAutofillSupported == true)
            }
            "isEnabled" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                    result.success(false)
                    return
                }
                val manager = activity.getSystemService(AutofillManager::class.java)
                result.success(manager?.hasEnabledAutofillServices() == true)
            }
            "openSettings" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                    result.success(false)
                    return
                }
                val intent = Intent(
                    Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE,
                    Uri.parse("package:${activity.packageName}"),
                )
                try {
                    activity.startActivity(intent)
                    result.success(true)
                } catch (_: ActivityNotFoundException) {
                    result.success(false)
                }
            }
            else -> result.notImplemented()
        }
    }
}
