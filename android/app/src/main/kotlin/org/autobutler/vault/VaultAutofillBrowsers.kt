// cspell:ignore sbrowser emmx duckduckgo vivaldi vanadium cromite fennec fdroid ironfox ironfoxoss Graphene ushr
package org.autobutler.vault

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import java.security.MessageDigest

/**
 * Trusted Android browser allowlist checked by package name and APK signing
 * certificate SHA-256 digest before `QuarkAutofillService` trusts
 * `AssistStructure.ViewNode.webDomain` (#3600, #3706).
 *
 * A non-browser or tampered app can populate arbitrary `webDomain` strings in
 * its own `AssistStructure` to phish credentials for another site. Any package
 * not verified here has its `webDomain` discarded and falls through to native
 * app matching (#3601).
 */
object VaultAutofillBrowsers {
    /**
     * Map of trusted browser package names to their verified release signing
     * certificate SHA-256 digests (lowercase 64-character hex, no colons).
     *
     * Every package listed here must also be declared under `<queries>` in
     * `AndroidManifest.xml` so Android 11+ package visibility allows reading
     * its signing certificates without `QUERY_ALL_PACKAGES`.
     */
    val ALLOWED_BROWSERS: Map<String, Set<String>> = mapOf(
        // Google Chrome (Stable and Beta)
        "com.android.chrome" to setOf(
            "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83",
        ),
        "com.chrome.beta" to setOf(
            "f0fd6c5b410f25cb25c3b53346c8972fae30f8ee7411df910480ad6b2d60db83",
        ),
        // Mozilla Firefox (Stable and Beta)
        "org.mozilla.firefox" to setOf(
            "a78b62a5165b4494b2fead9e76a280d22d937fee6251aece599446b2ea319b04",
        ),
        "org.mozilla.firefox_beta" to setOf(
            "a78b62a5165b4494b2fead9e76a280d22d937fee6251aece599446b2ea319b04",
        ),
        // Brave Browser (Stable and Beta)
        "com.brave.browser" to setOf(
            "9c2db70513515fdbfbbc585b3edf3d7123d4dc67c94ffd306361c1d79bbf18ac",
        ),
        "com.brave.browser_beta" to setOf(
            "9c2db70513515fdbfbbc585b3edf3d7123d4dc67c94ffd306361c1d79bbf18ac",
        ),
        // Samsung Internet (Stable and Beta)
        "com.sec.android.app.sbrowser" to setOf(
            "34df0e7a9f1cf1892e45c056b4973cd81ccf148a4050d11aea4ac5a65f900a42",
        ),
        "com.sec.android.app.sbrowser.beta" to setOf(
            "34df0e7a9f1cf1892e45c056b4973cd81ccf148a4050d11aea4ac5a65f900a42",
        ),
        // Microsoft Edge
        "com.microsoft.emmx" to setOf(
            "f6a17139956be7c7dd0e537710025dd21690ae805b20b619eed9d6678ac46b28",
            "01e1999710a82c2749b4d50c445dc85d670b6136089d0a766a73827c82a1eac9",
        ),
        // DuckDuckGo Privacy Browser
        "com.duckduckgo.mobile.android" to setOf(
            "bb7bb31c573c46a1da7fc5c528a6acf432108456feec50810c7f33694eb3d2d4",
        ),
        // Vivaldi Browser
        "com.vivaldi.browser" to setOf(
            "e8a78544655ba8c09817f732768f5689b1662ec4b2bc5a0bc0ec138d33ca3d1e",
        ),
        // GrapheneOS Vanadium
        "app.vanadium.browser" to setOf(
            "c6adb8b83c6d4c17d292afde56fd488a51d316ff8f2c11c5410223bff8a7dbb3",
        ),
        // Cromite
        "org.cromite.cromite" to setOf(
            "633fa41d8211d6d0916a819b89668c6de92e64232da67f9d16fd81c3b7e923ff",
        ),
        // Fennec F-Droid
        "org.mozilla.fennec_fdroid" to setOf(
            "06665358efd8ba05be236a47a12cb0958d7d75dd939d77c2b31f5398537ebdc5",
        ),
        // IronFox
        "org.ironfoxoss.ironfox" to setOf(
            "c5e291b5a571f9c8cd9a9799c2c94e02ec9703948893f2ca756d67b94204f904",
        ),
    )

    private const val HEX_CHARS = "0123456789abcdef"

    /**
     * Returns whether [packageName] is in [ALLOWED_BROWSERS] and its installed
     * APK is signed solely by a pinned release certificate. Fails closed if
     * the package cannot be queried, has multiple signers, or has a different
     * signing certificate.
     */
    fun isTrustedBrowser(context: Context, packageName: String?): Boolean {
        if (packageName.isNullOrEmpty() || packageName !in ALLOWED_BROWSERS) {
            return false
        }
        val digests = installedSignerDigests(context.packageManager, packageName) ?: return false
        return isTrustedDigest(packageName, digests)
    }

    /**
     * Reads the single active APK signing certificate SHA-256 digest (64
     * lowercase hex characters) for [packageName] via `PackageManager` (#3601).
     *
     * Fails closed (`null`) if [packageName] is blank, cannot be queried, has
     * no signers, or has multiple signers. Shared by browser trust checks and
     * native Android app matching so no entry is ever matched on package name
     * alone.
     */
    fun installedSingleSignerDigest(context: Context, packageName: String?): String? {
        val pkg = packageName?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val digests = installedSignerDigests(context.packageManager, pkg) ?: return null
        if (digests.size != 1) return null
        return digests[0].lowercase()
    }

    /**
     * Pure certificate verification helper: requires [packageName] to be
     * allowlisted, [signerDigests] to contain exactly one signer, and that
     * signer's SHA-256 hex digest to match the allowlist.
     */
    fun isTrustedDigest(packageName: String, signerDigests: List<String>): Boolean {
        val allowed = ALLOWED_BROWSERS[packageName] ?: return false
        if (signerDigests.size != 1) return false
        return signerDigests[0].lowercase() in allowed
    }

    /**
     * Resolves the human-readable application label for [packageName] to show
     * in the unlock dialog's anti-phishing prompt, falling back to
     * [packageName] when package metadata is unavailable.
     */
    fun resolveAppLabel(context: Context, packageName: String): String {
        val pm = context.packageManager
        return try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getApplicationInfo(packageName, PackageManager.ApplicationInfoFlags.of(0L))
            } else {
                @Suppress("DEPRECATION")
                pm.getApplicationInfo(packageName, 0)
            }
            pm.getApplicationLabel(info)?.toString()?.trim()?.takeIf { it.isNotEmpty() }
                ?: packageName
        } catch (_: Exception) {
            packageName
        }
    }

    /** Computes the lowercase hex SHA-256 digest of [bytes]. */
    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val out = StringBuilder(digest.size * 2)
        for (b in digest) {
            val unsigned = b.toInt() and 0xff
            out.append(HEX_CHARS[unsigned ushr 4])
            out.append(HEX_CHARS[unsigned and 0x0f])
        }
        return out.toString()
    }

    private fun installedSignerDigests(pm: PackageManager, packageName: String): List<String>? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.getPackageInfo(
                        packageName,
                        PackageManager.PackageInfoFlags.of(
                            PackageManager.GET_SIGNING_CERTIFICATES.toLong(),
                        ),
                    )
                } else {
                    @Suppress("DEPRECATION")
                    pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                }
                val signingInfo = info.signingInfo ?: return null
                if (signingInfo.hasMultipleSigners()) return null
                val signers = signingInfo.apkContentsSigners
                if (signers.isNullOrEmpty()) return null
                signers.map { sha256Hex(it.toByteArray()) }
            } else {
                @Suppress("DEPRECATION")
                val info = pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
                @Suppress("DEPRECATION")
                val signatures = info.signatures
                if (signatures.isNullOrEmpty()) return null
                signatures.map { sha256Hex(it.toByteArray()) }
            }
        } catch (_: Exception) {
            null
        }
    }
}
