package org.autobutler.vault

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.SaveCallback
import android.service.autofill.SaveRequest
import androidx.annotation.RequiresApi
import org.autobutler.R
import java.util.concurrent.atomic.AtomicInteger

/**
 * Android `AutofillService` that fills logins from Quark's shared encrypted
 * autofill vault (#3600, #3706).
 *
 * Security invariants:
 * - Enabled only on API 26+ via `@bool/quark_autofill_enabled` (`values-v26`).
 * - Never decrypts vault items or exposes passwords during `onFillRequest`.
 *   Every fillable suggestion requires biometric authentication in
 *   [AutofillUnlockActivity] bound to the hardware-backed Android Keystore
 *   cipher from #5291.
 * - Trusts `ViewNode.webDomain` only when the requesting package passes
 *   [VaultAutofillBrowsers.isTrustedBrowser] (package name + release signing
 *   certificate SHA-256).
 * - Never logs plaintext secrets, passwords, usernames, URLs, or vault keys.
 * - Returns no `SaveInfo`; saving new logins is tracked in #3602.
 */
@RequiresApi(Build.VERSION_CODES.O)
class QuarkAutofillService : AutofillService() {
    override fun onFillRequest(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback,
    ) {
        if (cancellationSignal.isCanceled) return

        val structure = request.fillContexts.lastOrNull()?.structure
        if (structure == null) {
            callback.onSuccess(null)
            return
        }

        val form = VaultAutofillParser.parse(structure)
        if (form == null || !form.hasFillableFields) {
            callback.onSuccess(null)
            return
        }

        // Never offer autofill inside Quark itself.
        if (form.requestingPackage == packageName) {
            callback.onSuccess(null)
            return
        }

        val trustedBrowser = VaultAutofillBrowsers.isTrustedBrowser(this, form.requestingPackage)
        val target = VaultAutofillMatcher.resolveTarget(
            requestingPackage = form.requestingPackage,
            rawWebDomain = form.webDomain,
            rawWebScheme = form.webScheme,
            isTrustedBrowser = trustedBrowser,
        )

        val readyAccounts = if (VaultAutofillMatcher.hasStrongBiometrics(this)) {
            VaultAutofillMatcher.findReadyAccounts(this).filter { it.snapshot.items.isNotEmpty() }
        } else {
            emptyList()
        }

        // Native apps must have a verifiable single signing certificate digest
        // before Quark ever offers to unlock or match logins (#3601).
        val nativeAppVerified = target is AutofillTarget.NativeApp &&
            VaultAutofillBrowsers.installedSingleSignerDigest(this, form.requestingPackage) != null

        val canUnlockAndMatch = readyAccounts.isNotEmpty() &&
            (target is AutofillTarget.WebDomain || nativeAppVerified)

        val dataset = if (canUnlockAndMatch) {
            val unlockIntent = AutofillUnlockActivity.createUnlockIntent(
                context = this,
                usernameId = form.usernameId,
                passwordId = form.passwordId,
                requestingPackage = form.requestingPackage,
                webDomain = (target as? AutofillTarget.WebDomain)?.domain,
                webScheme = (target as? AutofillTarget.WebDomain)?.scheme ?: "https",
            )
            val pendingIntent = PendingIntent.getActivity(
                this,
                nextRequestCode.incrementAndGet(),
                unlockIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val unlockSubtitle = when (target) {
                is AutofillTarget.WebDomain -> target.displayTarget
                is AutofillTarget.NativeApp ->
                    VaultAutofillBrowsers.resolveAppLabel(this, target.packageName)
            }
            VaultAutofillDatasets.buildAuthenticatedDataset(
                context = this,
                title = getString(R.string.autofill_unlock_title),
                subtitle = unlockSubtitle,
                usernameId = form.usernameId,
                passwordId = form.passwordId,
                authentication = pendingIntent.intentSender,
            )
        } else {
            val openIntent = AutofillUnlockActivity.createOpenQuarkIntent(this)
            val pendingIntent = PendingIntent.getActivity(
                this,
                nextRequestCode.incrementAndGet(),
                openIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val subtitle = if (target is AutofillTarget.NativeApp && readyAccounts.isNotEmpty()) {
                getString(R.string.autofill_no_match_app_subtitle)
            } else {
                getString(R.string.autofill_open_quark_subtitle)
            }
            VaultAutofillDatasets.buildAuthenticatedDataset(
                context = this,
                title = getString(R.string.autofill_open_quark_title),
                subtitle = subtitle,
                usernameId = form.usernameId,
                passwordId = form.passwordId,
                authentication = pendingIntent.intentSender,
            )
        }

        if (dataset == null) {
            callback.onSuccess(null)
            return
        }

        // Hook for #3602: SaveInfo is intentionally omitted until saving new
        // logins from Android autofill is implemented.
        val response = FillResponse.Builder()
            .addDataset(dataset)
            .build()
        callback.onSuccess(response)
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        // Saving new logins is implemented in #3602.
        callback.onSuccess()
    }

    private companion object {
        val nextRequestCode = AtomicInteger(3600)
    }
}
