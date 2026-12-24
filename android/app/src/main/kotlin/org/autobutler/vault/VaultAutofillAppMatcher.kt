// cspell:ignore assetlinks
package org.autobutler.vault

import android.content.Context

/**
 * Native Android app verification and matching logic (#3601).
 *
 * Security invariant: every stored link, pending link, and Digital Asset Links
 * match verifies BOTH `packageName` AND the installed APK's single-signer
 * SHA-256 certificate digest in constant time. Package name alone never
 * matches any vault entry.
 */
object VaultAutofillAppMatcher {
    private val SHA256_HEX_PATTERN = Regex("^[0-9a-f]{64}$")

    /**
     * Normalizes a SHA-256 certificate fingerprint (colon-separated or plain
     * hex, any case) to 64 lowercase hex characters, or returns `null` if
     * invalid.
     */
    fun normalizeSha256Hex(raw: String): String? {
        val sb = StringBuilder(64)
        for (ch in raw) {
            if (ch == ':' || ch.isWhitespace()) continue
            sb.append(ch.lowercaseChar())
        }
        val clean = sb.toString()
        return if (SHA256_HEX_PATTERN.matches(clean)) clean else null
    }

    /**
     * Formats a valid SHA-256 certificate fingerprint as uppercase
     * colon-separated hex pairs (`AA:BB:...`), or returns `null` if invalid.
     */
    fun formatSha256Colon(raw: String): String? {
        val hex = normalizeSha256Hex(raw) ?: return null
        val upper = hex.uppercase()
        val out = StringBuilder(95)
        var i = 0
        while (i < upper.length) {
            if (i > 0) out.append(':')
            out.append(upper, i, i + 2)
            i += 2
        }
        return out.toString()
    }

    /**
     * Constant-time check that [fingerprints] contains at least one valid
     * 64-hex SHA-256 digest equal to [signerDigestHex]. Fails closed on empty
     * lists or malformed digests.
     */
    fun matchesFingerprintList(fingerprints: List<String>, signerDigestHex: String): Boolean {
        val normalizedCandidate = normalizeSha256Hex(signerDigestHex) ?: return false
        val candidateBytes = normalizedCandidate.toByteArray(Charsets.US_ASCII)
        for (stored in fingerprints) {
            val normalizedStored = normalizeSha256Hex(stored) ?: continue
            if (VaultCrypto.constantTimeEquals(
                    normalizedStored.toByteArray(Charsets.US_ASCII),
                    candidateBytes,
                )
            ) {
                return true
            }
        }
        return false
    }

    /**
     * Whether [item]'s stored `androidApps` links match BOTH [packageName] and
     * [signerDigestHex]. Never matches on package name alone.
     */
    fun matchesStoredApp(
        item: VaultItemData,
        packageName: String,
        signerDigestHex: String,
    ): Boolean {
        val pkg = packageName.trim()
        if (pkg.isEmpty()) return false
        val normalizedDigest = normalizeSha256Hex(signerDigestHex) ?: return false
        return item.androidApps.any { app ->
            app.packageName == pkg && matchesFingerprintList(
                app.sha256CertFingerprints,
                normalizedDigest,
            )
        }
    }

    /**
     * Whether a decrypted login [item] matches a Digital Asset Links–verified
     * [domain], respecting [VaultItemData.kind] and [VaultItemData.matchMode].
     *
     * For `BASE_DOMAIN` (and `ORIGIN`/`STARTS_WITH`), also matches when the
     * entry's host is a subdomain of the verified [domain] (for example,
     * `login.example.com` when `example.com`'s `assetlinks.json` verified the
     * app).
     */
    fun matchesDalDomain(domain: String, item: VaultItemData): Boolean {
        if (item.kind != VaultItemKind.ENTRY) return false
        if (item.matchMode == VaultMatchMode.NEVER) return false
        val cleanDomain = VaultHosts.hostOf("https://$domain")
        if (cleanDomain.isEmpty()) return false
        if (VaultHosts.matches("https://$cleanDomain", item)) return true
        if (item.matchMode == VaultMatchMode.HOST) return false
        val entryHost = item.urlHost
        return entryHost.isNotEmpty() && entryHost.endsWith(".$cleanDomain")
    }
}

/**
 * [AppDomainResolver] implementation for #3601 backed by:
 * 1. The requesting app's verified single-signer SHA-256 certificate digest
 *    from `PackageManager` (never package name alone).
 * 2. Stored `androidApps` links inside decrypted vault entries.
 * 3. Local pending links queued by [AutofillUnlockActivity] before the next
 *    sync into the encrypted vault.
 * 4. Directly verified Digital Asset Links domains for the same
 *    `(packageName, signerDigest)` pair.
 */
class VerifiedAppDomainResolver(
    private val context: Context,
    private val accountKey: String,
    private val expectedPackageName: String,
    private val verifiedSignerDigest: String,
    private val verifiedDalDomains: List<String> = emptyList(),
) : AppDomainResolver {
    override fun resolveDomains(packageName: String): List<String> {
        if (packageName != expectedPackageName) return emptyList()
        return verifiedDalDomains
    }

    override fun matchesItem(packageName: String, item: VaultItemData): Boolean {
        if (packageName != expectedPackageName) return false
        return VaultAutofillAppMatcher.matchesStoredApp(item, packageName, verifiedSignerDigest)
    }

    override fun matchesOpenedItem(packageName: String, item: VaultOpenedItem): Boolean {
        if (packageName != expectedPackageName) return false
        if (VaultAutofillAppMatcher.matchesStoredApp(item.data, packageName, verifiedSignerDigest)) {
            return true
        }
        return VaultAutofillAppLinksStore.matchesPending(
            context = context,
            accountKey = accountKey,
            itemId = item.id,
            packageName = packageName,
            signerDigestHex = verifiedSignerDigest,
        )
    }
}
