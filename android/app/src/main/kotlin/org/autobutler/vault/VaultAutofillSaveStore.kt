package org.autobutler.vault

import android.os.SystemClock
import java.security.SecureRandom
import java.util.Arrays

/**
 * Non-secret metadata for a pending Android autofill save request (#3602).
 *
 * Safe to show in [AutofillSaveActivity]'s confirmation UI (site or app name
 * and username). Never holds the login password, and [toString] redacts
 * identifying fields so nothing leaks into logs.
 */
data class AutofillSaveMetadata(
    val saveId: String,
    val entryName: String,
    val url: String,
    val username: String,
    val requestingPackage: String,
    val appLabel: String,
    val isWebDomain: Boolean,
    val verifiedSignerDigest: String?,
) {
    override fun toString(): String =
        "AutofillSaveMetadata(saveId=$saveId, isWebDomain=$isWebDomain, redacted)"
}

/**
 * Ephemeral in-memory store for credentials awaiting user confirmation in
 * [AutofillSaveActivity] (#3602).
 *
 * Security invariants:
 * - Never writes plaintext credentials to disk or `SharedPreferences`.
 * - Lets [QuarkAutofillService] pass only an opaque random `saveId` in its
 *   `Intent` so passwords and usernames never cross an `Intent` boundary.
 * - Holds at most one pending login at a time: storing a new login wipes any
 *   previous pending password immediately.
 * - Stores passwords in a `CharArray` overwritten with `\u0000` on discard,
 *   expiry ([TTL_MILLIS]), replacement, or clear.
 * - Never logs credentials.
 */
object VaultAutofillSaveStore {
    /** Maximum lifetime of an unconfirmed pending save in memory (2 minutes). */
    const val TTL_MILLIS = 120_000L

    private const val SAVE_ID_BYTES = 16
    private const val HEX_CHARS = "0123456789abcdef"

    private class PendingEntry(
        val metadata: AutofillSaveMetadata,
        val password: CharArray,
        val createdAtElapsedMillis: Long,
    ) {
        fun wipe() {
            Arrays.fill(password, '\u0000')
        }
    }

    private val lock = Any()
    private val random = SecureRandom()
    private var current: PendingEntry? = null

    /**
     * Stores a pending login in memory and returns its opaque `saveId`.
     *
     * Copies [password] internally; callers should still wipe their own
     * [CharArray] in `finally`. Any previously pending entry is wiped first.
     */
    fun put(
        entryName: String,
        url: String,
        username: String,
        password: CharArray,
        requestingPackage: String,
        appLabel: String,
        isWebDomain: Boolean,
        verifiedSignerDigest: String?,
        nowElapsedMillis: Long = SystemClock.elapsedRealtime(),
    ): String {
        val saveId = nextSaveId()
        val metadata = AutofillSaveMetadata(
            saveId = saveId,
            entryName = entryName,
            url = url,
            username = username,
            requestingPackage = requestingPackage,
            appLabel = appLabel,
            isWebDomain = isWebDomain,
            verifiedSignerDigest = verifiedSignerDigest,
        )
        val entry = PendingEntry(
            metadata = metadata,
            password = password.copyOf(),
            createdAtElapsedMillis = nowElapsedMillis,
        )
        synchronized(lock) {
            current?.wipe()
            current = entry
        }
        return saveId
    }

    /**
     * Returns the non-secret metadata for [saveId], or `null` if absent or
     * expired (wiping expired entries automatically).
     */
    fun peekMetadata(
        saveId: String?,
        nowElapsedMillis: Long = SystemClock.elapsedRealtime(),
    ): AutofillSaveMetadata? {
        if (saveId.isNullOrEmpty()) return null
        synchronized(lock) {
            pruneExpiredLocked(nowElapsedMillis)
            val entry = current ?: return null
            if (entry.metadata.saveId != saveId) return null
            return entry.metadata
        }
    }

    /**
     * Returns a copy of the pending login password for [saveId], or `null` if
     * absent or expired. The caller MUST wipe the returned [CharArray] in a
     * `finally` block.
     */
    fun copyPassword(
        saveId: String?,
        nowElapsedMillis: Long = SystemClock.elapsedRealtime(),
    ): CharArray? {
        if (saveId.isNullOrEmpty()) return null
        synchronized(lock) {
            pruneExpiredLocked(nowElapsedMillis)
            val entry = current ?: return null
            if (entry.metadata.saveId != saveId) return null
            return entry.password.copyOf()
        }
    }

    /** Immediately wipes and removes the pending entry matching [saveId]. */
    fun discard(saveId: String?) {
        if (saveId.isNullOrEmpty()) return
        synchronized(lock) {
            val entry = current ?: return
            if (entry.metadata.saveId == saveId) {
                entry.wipe()
                current = null
            }
        }
    }

    /** Immediately wipes and clears any pending entry in memory. */
    fun clearAll() {
        synchronized(lock) {
            current?.wipe()
            current = null
        }
    }

    private fun pruneExpiredLocked(nowElapsedMillis: Long) {
        val entry = current ?: return
        val age = nowElapsedMillis - entry.createdAtElapsedMillis
        if (age < 0L || age > TTL_MILLIS) {
            entry.wipe()
            current = null
        }
    }

    private fun nextSaveId(): String {
        val bytes = ByteArray(SAVE_ID_BYTES)
        random.nextBytes(bytes)
        val out = StringBuilder(SAVE_ID_BYTES * 2)
        for (b in bytes) {
            val unsigned = b.toInt() and 0xff
            out.append(HEX_CHARS[unsigned ushr 4])
            out.append(HEX_CHARS[unsigned and 0x0f])
        }
        return out.toString()
    }
}
