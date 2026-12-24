package org.autobutler.vault

import android.content.Context
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException

/**
 * One pending native Android app link recorded locally when the user confirms
 * "Use this login for `<App>`?" in [AutofillUnlockActivity] (#3601).
 *
 * Holds zero secrets — only the opaque account key, server vault item ID,
 * package name, verified signing certificate SHA-256 fingerprint(s), and
 * display label. Drained into the encrypted vault item by Dart's
 * `VaultController` the next time the vault is unlocked in Quark.
 */
data class PendingAndroidAppLink(
    val accountKey: String,
    val itemId: Long,
    val packageName: String,
    val sha256CertFingerprints: List<String>,
    val label: String,
    val createdAtEpochMillis: Long,
)

/**
 * Atomic file-backed queue of pending native Android app links stored in
 * `noBackupFilesDir/vault-autofill/pending-app-links.json` (#3601).
 *
 * Placing the queue beside the autofill ciphertext cache guarantees it is
 * excluded from Android backup, private to Quark's UID, and wiped on sign-out,
 * vault deletion, biometric disable, or keystore invalidation.
 *
 * Every read and match requires BOTH `packageName` AND a verified SHA-256
 * signing certificate digest — never package name alone.
 */
object VaultAutofillAppLinksStore {
    private const val FILE_NAME = "pending-app-links.json"
    private const val SCHEMA = 1
    private val lock = Any()

    /**
     * Records a verified pending link between [itemId] and
     * ([packageName], [signerDigestHex]) for [accountKey]. Returns `false` if
     * any argument is invalid or [signerDigestHex] is not a valid SHA-256
     * digest.
     */
    fun record(
        context: Context,
        accountKey: String,
        itemId: Long,
        packageName: String,
        signerDigestHex: String,
        label: String,
        nowEpochMillis: Long = System.currentTimeMillis(),
    ): Boolean {
        if (!VaultCrypto.isValidAccountKey(accountKey) || itemId <= 0L) return false
        val pkg = packageName.trim()
        if (pkg.isEmpty()) return false
        val formattedDigest = VaultAutofillAppMatcher.formatSha256Colon(signerDigestHex)
            ?: return false
        val cleanLabel = label.trim()

        synchronized(lock) {
            val file = storeFile(context)
            val existing = readAllLocked(file).toMutableList()
            val matchIndex = existing.indexOfFirst {
                it.accountKey == accountKey && it.itemId == itemId && it.packageName == pkg
            }
            if (matchIndex >= 0) {
                val current = existing[matchIndex]
                val mergedFingerprints = mergeFingerprints(
                    current.sha256CertFingerprints,
                    formattedDigest,
                )
                existing[matchIndex] = current.copy(
                    sha256CertFingerprints = mergedFingerprints,
                    label = cleanLabel.ifEmpty { current.label },
                    createdAtEpochMillis = nowEpochMillis,
                )
            } else {
                existing.add(
                    PendingAndroidAppLink(
                        accountKey = accountKey,
                        itemId = itemId,
                        packageName = pkg,
                        sha256CertFingerprints = listOf(formattedDigest),
                        label = cleanLabel,
                        createdAtEpochMillis = nowEpochMillis,
                    ),
                )
            }
            return writeAllLocked(file, existing)
        }
    }

    /** Lists every valid pending link for [accountKey]. */
    fun listForAccount(context: Context, accountKey: String): List<PendingAndroidAppLink> {
        if (!VaultCrypto.isValidAccountKey(accountKey)) return emptyList()
        synchronized(lock) {
            return readAllLocked(storeFile(context)).filter { it.accountKey == accountKey }
        }
    }

    /**
     * Whether [itemId] in [accountKey] has a pending local link matching BOTH
     * [packageName] and [signerDigestHex]. Never matches on package name alone.
     */
    fun matchesPending(
        context: Context,
        accountKey: String,
        itemId: Long,
        packageName: String,
        signerDigestHex: String,
    ): Boolean {
        if (!VaultCrypto.isValidAccountKey(accountKey) || itemId <= 0L) return false
        val normalizedDigest = VaultAutofillAppMatcher.normalizeSha256Hex(signerDigestHex)
            ?: return false
        val pkg = packageName.trim()
        if (pkg.isEmpty()) return false
        return listForAccount(context, accountKey).any { pending ->
            pending.itemId == itemId &&
                pending.packageName == pkg &&
                VaultAutofillAppMatcher.matchesFingerprintList(
                    pending.sha256CertFingerprints,
                    normalizedDigest,
                )
        }
    }

    /** Removes one pending link after Dart has synced it into the vault. */
    fun remove(context: Context, accountKey: String, itemId: Long, packageName: String) {
        if (!VaultCrypto.isValidAccountKey(accountKey)) return
        val pkg = packageName.trim()
        synchronized(lock) {
            val file = storeFile(context)
            val current = readAllLocked(file)
            val next = current.filterNot {
                it.accountKey == accountKey && it.itemId == itemId && it.packageName == pkg
            }
            if (next.size != current.size) {
                writeAllLocked(file, next)
            }
        }
    }

    /**
     * Removes pending links for [packageName] in [accountKey] (scoped to
     * [itemId] when non-null), called when the user unlinks an app.
     */
    fun removePackage(
        context: Context,
        accountKey: String,
        packageName: String,
        itemId: Long? = null,
    ) {
        if (!VaultCrypto.isValidAccountKey(accountKey)) return
        val pkg = packageName.trim()
        if (pkg.isEmpty()) return
        synchronized(lock) {
            val file = storeFile(context)
            val current = readAllLocked(file)
            val next = current.filterNot {
                it.accountKey == accountKey &&
                    it.packageName == pkg &&
                    (itemId == null || it.itemId == itemId)
            }
            if (next.size != current.size) {
                writeAllLocked(file, next)
            }
        }
    }

    /** Clears every pending link for [accountKey]. */
    fun clearAccount(context: Context, accountKey: String) {
        if (!VaultCrypto.isValidAccountKey(accountKey)) return
        synchronized(lock) {
            val file = storeFile(context)
            val current = readAllLocked(file)
            val next = current.filterNot { it.accountKey == accountKey }
            if (next.size != current.size) {
                writeAllLocked(file, next)
            }
        }
    }

    /** Deletes the entire pending-links file. */
    fun clearAll(context: Context) {
        synchronized(lock) {
            val file = storeFile(context)
            file.delete()
            File(file.parentFile, "$FILE_NAME.tmp").delete()
        }
    }

    private fun storeFile(context: Context): File =
        File(VaultAutofillReader.cacheDirectory(context), FILE_NAME)

    private fun mergeFingerprints(existing: List<String>, added: String): List<String> {
        val seen = HashSet<String>()
        val result = ArrayList<String>(existing.size + 1)
        for (fp in existing + added) {
            val normalized = VaultAutofillAppMatcher.normalizeSha256Hex(fp) ?: continue
            if (seen.add(normalized)) {
                result.add(VaultAutofillAppMatcher.formatSha256Colon(normalized) ?: fp)
            }
        }
        return result
    }

    private fun readAllLocked(file: File): List<PendingAndroidAppLink> {
        if (!file.isFile) return emptyList()
        val raw = try {
            file.readText(Charsets.UTF_8)
        } catch (_: IOException) {
            return emptyList()
        }
        return decode(raw)
    }

    private fun writeAllLocked(file: File, links: List<PendingAndroidAppLink>): Boolean {
        val parent = file.parentFile ?: return false
        if (!parent.exists() && !parent.mkdirs()) return false
        if (links.isEmpty()) {
            file.delete()
            File(parent, "$FILE_NAME.tmp").delete()
            return true
        }
        val temp = File(parent, "$FILE_NAME.tmp")
        return try {
            temp.writeText(encode(links), Charsets.UTF_8)
            if (temp.renameTo(file)) {
                true
            } else {
                file.writeText(encode(links), Charsets.UTF_8)
                temp.delete()
                true
            }
        } catch (_: IOException) {
            temp.delete()
            false
        }
    }

    private fun encode(links: List<PendingAndroidAppLink>): String {
        val array = JSONArray()
        for (link in links) {
            val fps = JSONArray()
            for (fp in link.sha256CertFingerprints) {
                fps.put(fp)
            }
            val obj = JSONObject()
                .put("accountKey", link.accountKey)
                .put("itemId", link.itemId)
                .put("packageName", link.packageName)
                .put("sha256CertFingerprints", fps)
                .put("createdAtEpochMillis", link.createdAtEpochMillis)
            if (link.label.isNotEmpty()) {
                obj.put("label", link.label)
            }
            array.put(obj)
        }
        return JSONObject()
            .put("schema", SCHEMA)
            .put("links", array)
            .toString()
    }

    private fun decode(raw: String): List<PendingAndroidAppLink> {
        return try {
            val root = JSONObject(raw)
            if (root.optInt("schema", -1) != SCHEMA) return emptyList()
            val array = root.optJSONArray("links") ?: return emptyList()
            val out = ArrayList<PendingAndroidAppLink>(array.length())
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                val accountKey = obj.optString("accountKey", "")
                if (!VaultCrypto.isValidAccountKey(accountKey)) continue
                val itemId = obj.optLong("itemId", 0L)
                if (itemId <= 0L) continue
                val pkg = obj.optString("packageName", "").trim()
                if (pkg.isEmpty()) continue
                val rawFps = obj.optJSONArray("sha256CertFingerprints") ?: continue
                val fps = ArrayList<String>()
                for (j in 0 until rawFps.length()) {
                    val fp = (rawFps.opt(j) as? String)?.trim() ?: continue
                    val formatted = VaultAutofillAppMatcher.formatSha256Colon(fp) ?: continue
                    fps.add(formatted)
                }
                if (fps.isEmpty()) continue
                val label = obj.optString("label", "").trim()
                val createdAt = obj.optLong("createdAtEpochMillis", 0L)
                out.add(
                    PendingAndroidAppLink(
                        accountKey = accountKey,
                        itemId = itemId,
                        packageName = pkg,
                        sha256CertFingerprints = fps,
                        label = label,
                        createdAtEpochMillis = createdAt,
                    ),
                )
            }
            out
        } catch (_: JSONException) {
            emptyList()
        }
    }
}
