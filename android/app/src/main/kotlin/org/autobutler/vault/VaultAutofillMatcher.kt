package org.autobutler.vault

import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.os.Build
import androidx.annotation.RequiresApi
import org.autobutler.VaultKeyFile

/**
 * What an Android autofill request is trying to fill (#3600):
 * - [WebDomain]: a verified browser requesting credentials for a website.
 * - [NativeApp]: a native Android app (or an unverified package whose
 *   untrusted `webDomain` was discarded).
 */
sealed class AutofillTarget {
    /** Human-readable target name shown in prompts and messages. */
    abstract val displayTarget: String

    /** Requesting Android package name. */
    abstract val packageName: String

    /** Verified browser request for [domain] over [scheme]. */
    data class WebDomain(
        val domain: String,
        val scheme: String = "https",
        override val packageName: String,
    ) : AutofillTarget() {
        val matchUrl: String get() = "$scheme://$domain"
        override val displayTarget: String get() = VaultHosts.hostOf(matchUrl).ifEmpty { domain }
    }

    /** Native Android application package with no trusted web domain. */
    data class NativeApp(
        override val packageName: String,
    ) : AutofillTarget() {
        override val displayTarget: String get() = packageName
    }
}

/**
 * Extension point for native Android app matching (#3601): Digital Asset Links
 * domain resolution and per-item stored Android package + signing certificate
 * associations plug in here.
 */
interface AppDomainResolver {
    /** Returns verified web domains associated with [packageName]. */
    fun resolveDomains(packageName: String): List<String>

    /** Whether [item] is explicitly linked to [packageName] (and verified cert). */
    fun matchesItem(packageName: String, item: VaultItemData): Boolean

    /**
     * Whether opened [item] (carrying its server item ID) is explicitly linked
     * to [packageName], including verified local pending links.
     */
    fun matchesOpenedItem(packageName: String, item: VaultOpenedItem): Boolean =
        matchesItem(packageName, item.data)
}

/**
 * Default resolver used until #3601 lands: matches nothing for a native app
 * package that has no trusted browser `webDomain` (#3600).
 */
object NoOpAppDomainResolver : AppDomainResolver {
    override fun resolveDomains(packageName: String): List<String> = emptyList()

    override fun matchesItem(packageName: String, item: VaultItemData): Boolean = false
}

/**
 * An account whose wrapped vault key file and autofill ciphertext snapshot
 * both exist on disk and agree on their 16-byte BLAKE2b fingerprint.
 */
data class AutofillAccountCandidate(
    val accountKey: String,
    val snapshot: VaultAutofillSnapshot,
    val keyRecord: VaultKeyFile.Record,
)

/**
 * Target resolution, account readiness checks, and vault entry matching for
 * Android autofill (#3600), reusing [VaultHosts] and [VaultAutofillReader]
 * from #3597 with zero duplicated crypto or URL parsing.
 */
object VaultAutofillMatcher {
    /**
     * Resolves an autofill target from the parsed form and browser trust check.
     *
     * `rawWebDomain` is accepted ONLY when [isTrustedBrowser] is `true` and
     * parses to a non-empty host via [VaultHosts.hostOf]. Otherwise it is
     * discarded and the target becomes [AutofillTarget.NativeApp].
     */
    fun resolveTarget(
        requestingPackage: String,
        rawWebDomain: String?,
        rawWebScheme: String = "https",
        isTrustedBrowser: Boolean,
    ): AutofillTarget {
        if (isTrustedBrowser && !rawWebDomain.isNullOrBlank()) {
            val scheme = if (rawWebScheme.equals("http", ignoreCase = true)) "http" else "https"
            val host = VaultHosts.hostOf("$scheme://${rawWebDomain.trim()}")
            if (host.isNotEmpty()) {
                return AutofillTarget.WebDomain(
                    domain = host,
                    scheme = scheme,
                    packageName = requestingPackage,
                )
            }
        }
        return AutofillTarget.NativeApp(packageName = requestingPackage)
    }

    /**
     * Whether [target] can potentially match vault items under [appResolver].
     *
     * Until #3601 supplies an [AppDomainResolver], native apps with no trusted
     * browser domain match nothing, so `QuarkAutofillService` can immediately
     * offer "Open Quark" without an unnecessary biometric prompt.
     */
    fun canMatch(
        target: AutofillTarget,
        appResolver: AppDomainResolver = NoOpAppDomainResolver,
    ): Boolean = when (target) {
        is AutofillTarget.WebDomain -> true
        is AutofillTarget.NativeApp -> appResolver !== NoOpAppDomainResolver
    }

    /**
     * Filters decrypted [items] for [target], delegating all web host matching
     * to [VaultHosts.matches] (#3597) and native app matching to [appResolver]
     * (#3601).
     */
    fun match(
        target: AutofillTarget,
        items: List<VaultOpenedItem>,
        appResolver: AppDomainResolver = NoOpAppDomainResolver,
    ): List<VaultOpenedItem> = when (target) {
        is AutofillTarget.WebDomain -> items.filter { VaultHosts.matches(target.matchUrl, it.data) }
        is AutofillTarget.NativeApp -> {
            val associatedDomains = appResolver.resolveDomains(target.packageName)
            items.filter { opened ->
                if (opened.data.kind != VaultItemKind.ENTRY) return@filter false
                if (opened.data.matchMode == VaultMatchMode.NEVER) return@filter false
                if (appResolver.matchesOpenedItem(target.packageName, opened)) return@filter true
                associatedDomains.any { domain ->
                    VaultAutofillAppMatcher.matchesDalDomain(domain, opened.data)
                }
            }
        }
    }

    /**
     * Finds every cached account that has a valid wrapped vault key
     * (`VaultKeyFile`), a valid ciphertext snapshot (`VaultAutofillSnapshot`)
     * with matching 16-byte BLAKE2b fingerprints, and passes pre-unlock
     * manifest/head-pin checks (#5486). Never prompts for biometrics and never
     * decrypts any vault data.
     */
    fun findReadyAccounts(context: Context): List<AutofillAccountCandidate> {
        val cacheDir = VaultAutofillReader.cacheDirectory(context)
        val keyDir = VaultAutofillReader.keyDirectory(context)
        val accountKeys = VaultAutofillReader.listCachedAccountKeys(cacheDir)
        val ready = ArrayList<AutofillAccountCandidate>()
        for (accountKey in accountKeys) {
            val snapshot = VaultAutofillReader.readSnapshot(cacheDir, accountKey) ?: continue
            val record = VaultKeyFile.read(keyDir, accountKey) ?: continue
            if (!VaultCrypto.constantTimeEquals(record.fingerprint, snapshot.keyFingerprint)) {
                continue
            }
            val headPinResult = VaultAutofillReader.readHeadPin(context, accountKey)
            if (!VaultIntegrity.verifyPreUnlock(snapshot, record.fingerprint, headPinResult)) {
                continue
            }
            ready.add(
                AutofillAccountCandidate(
                    accountKey = accountKey,
                    snapshot = snapshot,
                    keyRecord = record,
                ),
            )
        }
        return ready
    }

    /**
     * Whether any cached account with a matching wrapped vault key fails
     * pre-unlock manifest or head-pin verification (#5486), so autofill can
     * immediately prompt the user in plain words to open Quark and check their
     * vault.
     */
    fun hasIntegrityFailure(context: Context): Boolean {
        val cacheDir = VaultAutofillReader.cacheDirectory(context)
        val keyDir = VaultAutofillReader.keyDirectory(context)
        for (accountKey in VaultAutofillReader.listCachedAccountKeys(cacheDir)) {
            val snapshot = VaultAutofillReader.readSnapshot(cacheDir, accountKey) ?: continue
            val record = VaultKeyFile.read(keyDir, accountKey) ?: continue
            if (!VaultCrypto.constantTimeEquals(record.fingerprint, snapshot.keyFingerprint)) {
                continue
            }
            val headPinResult = VaultAutofillReader.readHeadPin(context, accountKey)
            if (!VaultIntegrity.verifyPreUnlock(snapshot, record.fingerprint, headPinResult)) {
                return true
            }
        }
        return false
    }

    /**
     * Whether this device is API 29+ and reports enrolled strong biometrics
     * (`BIOMETRIC_STRONG`), matching `VaultKeystoreChannel` (#5291).
     */
    fun hasStrongBiometrics(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        return canAuthenticateStrong(context) == BiometricManager.BIOMETRIC_SUCCESS
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun canAuthenticateStrong(context: Context): Int {
        val manager = context.getSystemService(BiometricManager::class.java)
            ?: return BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            manager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)
        } else {
            @Suppress("DEPRECATION")
            manager.canAuthenticate()
        }
    }
}
