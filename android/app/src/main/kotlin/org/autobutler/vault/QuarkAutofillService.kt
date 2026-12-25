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
 * Android `AutofillService` that fills and saves logins with Quark's shared
 * encrypted autofill vault (#3600, #3601, #3602, #3706).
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
 * - Attaches `SaveInfo` for verified web or native login forms with a password
 *   field and handles `onSaveRequest` through [AutofillSaveActivity] and
 *   [VaultAutofillSaveBridge] (#3602), never putting plaintext credentials into
 *   an `Intent` or on disk.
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

        // Never offer autofill or save inside Quark itself.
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
        // before Quark ever offers to unlock, match, or save logins (#3601, #3602).
        val nativeAppVerified = target is AutofillTarget.NativeApp &&
            VaultAutofillBrowsers.installedSingleSignerDigest(this, form.requestingPackage) != null

        val targetDisplayName = when (target) {
            is AutofillTarget.WebDomain -> target.displayTarget
            is AutofillTarget.NativeApp ->
                VaultAutofillBrowsers.resolveAppLabel(this, target.packageName)
        }

        val integrityFailed = VaultAutofillMatcher.hasIntegrityFailure(this)
        val canUnlockAndMatch = !integrityFailed &&
            readyAccounts.isNotEmpty() &&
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
            VaultAutofillDatasets.buildAuthenticatedDataset(
                context = this,
                title = getString(R.string.autofill_unlock_title),
                subtitle = targetDisplayName,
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
            val subtitle = when {
                integrityFailed -> getString(R.string.autofill_check_vault_subtitle)
                target is AutofillTarget.NativeApp && readyAccounts.isNotEmpty() ->
                    getString(R.string.autofill_no_match_app_subtitle)
                else -> getString(R.string.autofill_open_quark_subtitle)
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

        val responseBuilder = FillResponse.Builder().addDataset(dataset)
        if (!integrityFailed && (target is AutofillTarget.WebDomain || nativeAppVerified)) {
            val saveInfo = VaultAutofillSaveParser.buildSaveInfo(
                context = this,
                form = form,
                targetDisplayName = targetDisplayName,
            )
            if (saveInfo != null) {
                responseBuilder.setSaveInfo(saveInfo)
            }
        }
        callback.onSuccess(responseBuilder.build())
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        val structures = request.fillContexts.mapNotNull { it.structure }
        val parsed = VaultAutofillSaveParser.parse(structures)
        if (parsed == null) {
            callback.onSuccess()
            return
        }

        try {
            // Never save logins submitted inside Quark itself.
            if (parsed.requestingPackage == packageName) {
                callback.onSuccess()
                return
            }

            val trustedBrowser = VaultAutofillBrowsers.isTrustedBrowser(
                this,
                parsed.requestingPackage,
            )
            val target = VaultAutofillMatcher.resolveTarget(
                requestingPackage = parsed.requestingPackage,
                rawWebDomain = parsed.webDomain,
                rawWebScheme = parsed.webScheme,
                isTrustedBrowser = trustedBrowser,
            )
            val appLabel = VaultAutofillBrowsers.resolveAppLabel(this, parsed.requestingPackage)

            val entryName: String
            val url: String
            val isWebDomain: Boolean
            val verifiedSignerDigest: String?
            when (target) {
                is AutofillTarget.WebDomain -> {
                    entryName = target.displayTarget
                    url = target.matchUrl
                    isWebDomain = true
                    verifiedSignerDigest = null
                }
                is AutofillTarget.NativeApp -> {
                    val signerDigest = VaultAutofillBrowsers.installedSingleSignerDigest(
                        this,
                        target.packageName,
                    )
                    if (signerDigest == null) {
                        callback.onSuccess()
                        return
                    }
                    entryName = appLabel
                    url = ""
                    isWebDomain = false
                    verifiedSignerDigest = signerDigest
                }
            }

            val saveId = VaultAutofillSaveStore.put(
                entryName = entryName,
                url = url,
                username = parsed.username,
                password = parsed.password,
                requestingPackage = parsed.requestingPackage,
                appLabel = appLabel,
                isWebDomain = isWebDomain,
                verifiedSignerDigest = verifiedSignerDigest,
            )

            val saveIntent = AutofillSaveActivity.createSaveIntent(this, saveId)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val pendingIntent = PendingIntent.getActivity(
                    this,
                    nextRequestCode.incrementAndGet(),
                    saveIntent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
                callback.onSuccess(pendingIntent.intentSender)
            } else {
                saveIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                try {
                    startActivity(saveIntent)
                } catch (_: Exception) {
                    VaultAutofillSaveStore.discard(saveId)
                }
                callback.onSuccess()
            }
        } finally {
            parsed.wipe()
        }
    }

    private companion object {
        val nextRequestCode = AtomicInteger(3600)
    }
}
