package org.autobutler.vault

import android.app.Activity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Platform channel (`org.autobutler/vault_autofill_app_links`) letting Dart's
 * `VaultController` read and clear pending native Android app links recorded
 * by [AutofillUnlockActivity] (#3601).
 */
object VaultAutofillAppLinksChannel {
    const val CHANNEL = "org.autobutler/vault_autofill_app_links"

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
                "listPending" -> result.success(emptyList<Map<String, Any>>())
                "removePending", "removePendingPackage", "clearPendingForAccount" ->
                    result.success(null)
                else -> result.notImplemented()
            }
            return
        }

        when (call.method) {
            "listPending" -> {
                val accountKey = call.argument<String>("accountKey") ?: ""
                val pending = VaultAutofillAppLinksStore.listForAccount(activity, accountKey)
                val payload = pending.map { link ->
                    mapOf(
                        "accountKey" to link.accountKey,
                        "itemId" to link.itemId,
                        "packageName" to link.packageName,
                        "sha256CertFingerprints" to link.sha256CertFingerprints,
                        "label" to link.label,
                    )
                }
                result.success(payload)
            }
            "removePending" -> {
                val accountKey = call.argument<String>("accountKey") ?: ""
                val itemId = call.argument<Number>("itemId")?.toLong() ?: 0L
                val packageName = call.argument<String>("packageName") ?: ""
                if (itemId > 0L && packageName.isNotEmpty()) {
                    VaultAutofillAppLinksStore.remove(activity, accountKey, itemId, packageName)
                }
                result.success(null)
            }
            "removePendingPackage" -> {
                val accountKey = call.argument<String>("accountKey") ?: ""
                val packageName = call.argument<String>("packageName") ?: ""
                val itemId = call.argument<Number>("itemId")?.toLong()
                if (packageName.isNotEmpty()) {
                    VaultAutofillAppLinksStore.removePackage(
                        context = activity,
                        accountKey = accountKey,
                        packageName = packageName,
                        itemId = itemId,
                    )
                }
                result.success(null)
            }
            "clearPendingForAccount" -> {
                val accountKey = call.argument<String>("accountKey") ?: ""
                if (accountKey.isNotEmpty()) {
                    VaultAutofillAppLinksStore.clearAccount(activity, accountKey)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}
