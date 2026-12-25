// cspell:ignore ushr FFFFL
package org.autobutler.vault

import android.content.Context
import android.security.keystore.KeyPermanentlyInvalidatedException
import org.autobutler.VaultIntegrityHeadFile
import org.autobutler.VaultKeyFile
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.InvalidKeyException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Outcome of preparing an Android Keystore `AES/GCM/NoPadding` decrypt [Cipher]
 * for a biometric `BiometricPrompt.CryptoObject` check.
 */
sealed class VaultKeyPrepareResult {
    /** Keystore cipher initialized and ready for `BiometricPrompt.CryptoObject(cipher)`. */
    class Ready(
        val accountKey: String,
        val record: VaultKeyFile.Record,
        val cipher: Cipher,
    ) : VaultKeyPrepareResult()

    /** No wrapped key or keystore entry is available for this account. */
    data object Unavailable : VaultKeyPrepareResult()

    /** Biometric enrollment changed and permanently invalidated the keystore key. */
    data object Invalidated : VaultKeyPrepareResult()

    /** Cipher initialization failed for another reason. */
    data object Failed : VaultKeyPrepareResult()
}

/**
 * Outcome of opening a shared autofill ciphertext cache snapshot.
 */
sealed class VaultReadResult {
    /** Decrypted items paired with the snapshot metadata. */
    data class Success(
        val snapshot: VaultAutofillSnapshot,
        val items: List<VaultOpenedItem>,
    ) : VaultReadResult()

    /** Cache file or account key is absent. */
    data object Unavailable : VaultReadResult()

    /** The vault key's BLAKE2b fingerprint disagrees with the cache snapshot. */
    data object FingerprintMismatch : VaultReadResult()

    /** The cache JSON could not be parsed or uses an unsupported schema. */
    data object MalformedCache : VaultReadResult()

    /**
     * Manifest MAC, item digest, or local keystore head-pin verification failed
     * (rollback, downgrade, same-counter fork, key replacement, swapped IDs, or
     * tampered/omitted/extra items, #5486). Autofill must fail closed and
     * prompt the user to open Quark and check their vault.
     */
    data object IntegrityFailed : VaultReadResult()

    /** Key unwrapping or reading failed. */
    data object Failed : VaultReadResult()
}

/**
 * Fixed 65-byte non-secret head pin kept per `(host, username)` in the Android
 * Keystore (`VaultIntegrityHeadFile`, #3617, #5486).
 *
 * Binary layout (version 1):
 * - byte 0: version (`1`)
 * - bytes 1..16: `keyFp` (16 bytes)
 * - bytes 17..24: `counter` (big-endian unsigned 64-bit, in `1..2^53 - 1`)
 * - bytes 25..56: `headHash` (32 bytes)
 * - bytes 57..64: `writtenAtMillis` (big-endian unsigned 64-bit)
 */
data class VaultIntegrityPin(
    val keyFp: ByteArray,
    val counter: Long,
    val headHash: ByteArray,
    val writtenAtMillis: Long,
) {
    /** Encodes this pin into its canonical 65-byte representation. */
    fun encode(): ByteArray {
        require(keyFp.size == VaultCrypto.FINGERPRINT_BYTES) { "keyFp must be 16 bytes" }
        require(headHash.size == VaultCrypto.DIGEST_BYTES) { "headHash must be 32 bytes" }
        require(counter in 1L..VaultIntegrity.MAX_SAFE_INT) { "counter out of range" }
        require(writtenAtMillis in 0L..VaultIntegrity.MAX_SAFE_INT) {
            "writtenAtMillis out of range"
        }
        val bytes = ByteArray(BYTE_LENGTH)
        bytes[0] = VERSION
        System.arraycopy(keyFp, 0, bytes, 1, VaultCrypto.FINGERPRINT_BYTES)
        VaultIntegrity.writeBe64(bytes, 17, counter)
        System.arraycopy(headHash, 0, bytes, 25, VaultCrypto.DIGEST_BYTES)
        VaultIntegrity.writeBe64(bytes, 57, writtenAtMillis)
        return bytes
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is VaultIntegrityPin) return false
        return counter == other.counter &&
            writtenAtMillis == other.writtenAtMillis &&
            VaultCrypto.constantTimeEquals(keyFp, other.keyFp) &&
            VaultCrypto.constantTimeEquals(headHash, other.headHash)
    }

    override fun hashCode(): Int {
        var result = counter.hashCode()
        result = 31 * result + writtenAtMillis.hashCode()
        result = 31 * result + keyFp.contentHashCode()
        result = 31 * result + headHash.contentHashCode()
        return result
    }

    companion object {
        const val VERSION: Byte = 1
        const val BYTE_LENGTH = VaultIntegrityHeadFile.HEAD_BYTES

        /**
         * Decodes a 65-byte head pin, or returns `null` when malformed or using
         * an unsupported version.
         */
        fun decode(bytes: ByteArray): VaultIntegrityPin? {
            if (bytes.size != BYTE_LENGTH || bytes[0] != VERSION) return null
            val counter = VaultIntegrity.readBe64(bytes, 17) ?: return null
            val writtenAtMillis = VaultIntegrity.readBe64(bytes, 57) ?: return null
            if (counter < 1L) return null
            return VaultIntegrityPin(
                keyFp = bytes.copyOfRange(1, 17),
                counter = counter,
                headHash = bytes.copyOfRange(25, 57),
                writtenAtMillis = writtenAtMillis,
            )
        }
    }
}

/**
 * Outcome of reading an account's stored head pin from `noBackupFilesDir/vault-head/`.
 *
 * Distinguishes [Absent] (no pin recorded yet, eligible for Trust On First Use)
 * from [Corrupt] (file present on disk or keystore key missing/tampered, which
 * must fail closed rather than silently downgrading to TOFU).
 */
sealed class VaultHeadPinReadResult {
    /** No head-pin file exists on disk for this account yet. */
    data object Absent : VaultHeadPinReadResult()

    /** A valid 65-byte head pin was unwrapped and authenticated. */
    data class Present(val pin: VaultIntegrityPin) : VaultHeadPinReadResult()

    /** A head-pin file exists or was requested with an invalid key, and could not be verified. */
    data object Corrupt : VaultHeadPinReadResult()
}

/** One `(id, itemDigest)` entry inside a parsed [VaultIntegrityManifest]. */
data class VaultIntegrityManifestEntry(
    val id: Long,
    val digest: ByteArray,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is VaultIntegrityManifestEntry) return false
        return id == other.id && VaultCrypto.constantTimeEquals(digest, other.digest)
    }

    override fun hashCode(): Int = 31 * id.hashCode() + digest.contentHashCode()
}

/** A parsed vault manifest (`lib/services/vault_integrity.dart`, #3617, #5486). */
class VaultIntegrityManifest(
    val keyFp: ByteArray,
    val counter: Long,
    val writtenAtMillis: Long,
    val entries: List<VaultIntegrityManifestEntry>,
    val rawBytes: ByteArray,
    val headHash: ByteArray,
)

/**
 * Binary manifest parser, item-digest calculator, and head-pin verifier pinned
 * to `lib/services/vault_integrity.dart` (#3617, #5486).
 */
object VaultIntegrity {
    /** Maximum safe positive JSON integer ID (`2^53 - 1`). */
    const val MAX_SAFE_INT = 0x1FFF_FFFF_FFFF_FFFFL

    /** Upper bound on a serialized manifest (1 MiB). */
    const val MAX_MANIFEST_BYTES = 1 shl 20

    const val DIGEST_BYTES = VaultCrypto.DIGEST_BYTES
    const val ENTRY_BYTES = 8 + DIGEST_BYTES
    const val HEADER_BYTES = 60
    const val FIXED_OVERHEAD_BYTES = HEADER_BYTES + DIGEST_BYTES

    private val MANIFEST_PREFIX = "quark-vault-manifest-v1\u0000".toByteArray(Charsets.UTF_8)
    private val ITEM_DIGEST_PREFIX = "quark-vault-item-digest-v1\u0000".toByteArray(Charsets.UTF_8)
    private val HEAD_HASH_PREFIX = "quark-vault-head-v1\u0000".toByteArray(Charsets.UTF_8)

    /** Reads a big-endian unsigned 64-bit integer within `0..MAX_SAFE_INT`. */
    fun readBe64(bytes: ByteArray, offset: Int): Long? {
        if (offset < 0 || offset + 8 > bytes.size) return null
        val high = readBe32Unsigned(bytes, offset)
        val low = readBe32Unsigned(bytes, offset + 4)
        if (high > 0x001F_FFFFL) return null
        return (high shl 32) or low
    }

    /** Writes a safe integer in `0..MAX_SAFE_INT` as 8 big-endian bytes. */
    fun writeBe64(bytes: ByteArray, offset: Int, value: Long) {
        require(value in 0L..MAX_SAFE_INT) { "be64 value out of range" }
        writeBe32(bytes, offset, (value ushr 32).toInt())
        writeBe32(bytes, offset + 4, (value and 0xFFFF_FFFFL).toInt())
    }

    /** Reads an unsigned 32-bit big-endian integer into a non-negative [Long]. */
    fun readBe32Unsigned(bytes: ByteArray, offset: Int): Long =
        ((bytes[offset].toLong() and 0xffL) shl 24) or
            ((bytes[offset + 1].toLong() and 0xffL) shl 16) or
            ((bytes[offset + 2].toLong() and 0xffL) shl 8) or
            (bytes[offset + 3].toLong() and 0xffL)

    /** Writes the lower 32 bits of [value] in big-endian byte order. */
    fun writeBe32(bytes: ByteArray, offset: Int, value: Int) {
        bytes[offset] = ((value ushr 24) and 0xff).toByte()
        bytes[offset + 1] = ((value ushr 16) and 0xff).toByte()
        bytes[offset + 2] = ((value ushr 8) and 0xff).toByte()
        bytes[offset + 3] = (value and 0xff).toByte()
    }

    /**
     * Computes the 32-byte domain-separated item digest for [item]:
     * `BLAKE2b-256("quark-vault-item-digest-v1\0" || be64(id) || be32(formatVersion) || be32(len(nonce)) || nonce || be32(len(ciphertext)) || ciphertext)`.
     *
     * Returns `null` if [item.id] or [item.formatVersion] is out of range.
     */
    fun itemDigest(item: VaultCiphertextItem): ByteArray? {
        if (item.id < 1L || item.id > MAX_SAFE_INT || item.formatVersion < 1) {
            return null
        }
        val total = ITEM_DIGEST_PREFIX.size + 8 + 4 + 4 + item.nonce.size + 4 + item.ciphertext.size
        val buffer = ByteArray(total)
        var offset = 0
        System.arraycopy(ITEM_DIGEST_PREFIX, 0, buffer, offset, ITEM_DIGEST_PREFIX.size)
        offset += ITEM_DIGEST_PREFIX.size
        writeBe64(buffer, offset, item.id)
        offset += 8
        writeBe32(buffer, offset, item.formatVersion)
        offset += 4
        writeBe32(buffer, offset, item.nonce.size)
        offset += 4
        System.arraycopy(item.nonce, 0, buffer, offset, item.nonce.size)
        offset += item.nonce.size
        writeBe32(buffer, offset, item.ciphertext.size)
        offset += 4
        System.arraycopy(item.ciphertext, 0, buffer, offset, item.ciphertext.size)
        return VaultCrypto.hash256(buffer)
    }

    /** Computes `BLAKE2b-256("quark-vault-head-v1\0" || manifest)`. */
    fun headHash(manifest: ByteArray): ByteArray {
        val buffer = ByteArray(HEAD_HASH_PREFIX.size + manifest.size)
        System.arraycopy(HEAD_HASH_PREFIX, 0, buffer, 0, HEAD_HASH_PREFIX.size)
        System.arraycopy(manifest, 0, buffer, HEAD_HASH_PREFIX.size, manifest.size)
        return VaultCrypto.hash256(buffer)
    }

    /**
     * Parses [bytes], checks framing, verifies the keyed BLAKE2b-256 MAC under
     * [vaultKey] in constant time, verifies `keyFp`, and checks strictly
     * ascending unique item IDs. Returns `null` on any failure.
     */
    fun parseAndVerify(bytes: ByteArray, vaultKey: ByteArray): VaultIntegrityManifest? {
        if (vaultKey.size != VaultCrypto.KEY_BYTES) return null
        val count = checkFramingAndCount(bytes) ?: return null

        val body = bytes.copyOfRange(0, bytes.size - DIGEST_BYTES)
        val providedMac = bytes.copyOfRange(bytes.size - DIGEST_BYTES, bytes.size)
        val expectedMac = VaultCrypto.manifestMac(body, vaultKey)
        if (!VaultCrypto.constantTimeEquals(providedMac, expectedMac)) {
            return null
        }

        val expectedKeyFp = VaultCrypto.fingerprint(vaultKey)
        return parseValidatedStructure(bytes, count, expectedKeyFp)
    }

    /**
     * Pre-biometric check over [snapshot], [expectedFingerprint] (from
     * `VaultKeyFile`), and [headPinResult] without requiring `vaultKey`.
     *
     * Catches corrupt head pins, key replacements, stripped manifests,
     * whole-vault rollbacks, same-counter forks, and item-digest mismatches
     * before prompting for biometrics.
     */
    fun verifyPreUnlock(
        snapshot: VaultAutofillSnapshot,
        expectedFingerprint: ByteArray,
        headPinResult: VaultHeadPinReadResult,
    ): Boolean {
        if (snapshot.schema != VaultAutofillSnapshot.SCHEMA) return false
        if (expectedFingerprint.size != VaultCrypto.FINGERPRINT_BYTES) return false
        if (!VaultCrypto.constantTimeEquals(expectedFingerprint, snapshot.keyFingerprint)) {
            return false
        }
        val pin = when (headPinResult) {
            is VaultHeadPinReadResult.Corrupt -> return false
            is VaultHeadPinReadResult.Absent -> null
            is VaultHeadPinReadResult.Present -> headPinResult.pin
        }
        if (snapshot.counter < 0L || snapshot.counter > MAX_SAFE_INT) return false
        if (pin != null && !VaultCrypto.constantTimeEquals(pin.keyFp, expectedFingerprint)) {
            return false
        }

        val rawManifest = snapshot.manifest
        if (rawManifest == null) {
            return snapshot.counter == 0L && pin == null
        }
        if (snapshot.counter <= 0L) return false
        val count = checkFramingAndCount(rawManifest) ?: return false
        val manifest = parseValidatedStructure(rawManifest, count, expectedFingerprint)
            ?: return false
        return verifyItemsAndPin(snapshot, manifest, pin)
    }

    /**
     * Full post-unlock verification over [snapshot], [vaultKey], and
     * [headPinResult] (#5486). Returns `null` when valid, or the exact
     * [VaultReadResult] failure reason when autofill must fail closed.
     */
    fun verifySnapshot(
        snapshot: VaultAutofillSnapshot,
        vaultKey: ByteArray,
        headPinResult: VaultHeadPinReadResult,
    ): VaultReadResult? {
        if (snapshot.schema != VaultAutofillSnapshot.SCHEMA) {
            return VaultReadResult.MalformedCache
        }
        if (vaultKey.size != VaultCrypto.KEY_BYTES) {
            return VaultReadResult.FingerprintMismatch
        }
        val keyFp = VaultCrypto.fingerprint(vaultKey)
        if (!VaultCrypto.constantTimeEquals(keyFp, snapshot.keyFingerprint)) {
            return VaultReadResult.FingerprintMismatch
        }

        val pin = when (headPinResult) {
            is VaultHeadPinReadResult.Corrupt -> return VaultReadResult.IntegrityFailed
            is VaultHeadPinReadResult.Absent -> null
            is VaultHeadPinReadResult.Present -> headPinResult.pin
        }
        if (snapshot.counter < 0L || snapshot.counter > MAX_SAFE_INT) {
            return VaultReadResult.IntegrityFailed
        }
        if (pin != null && !VaultCrypto.constantTimeEquals(pin.keyFp, keyFp)) {
            return VaultReadResult.IntegrityFailed
        }

        val rawManifest = snapshot.manifest
        if (rawManifest == null) {
            return if (snapshot.counter == 0L && pin == null) {
                null
            } else {
                VaultReadResult.IntegrityFailed
            }
        }
        if (snapshot.counter <= 0L) {
            return VaultReadResult.IntegrityFailed
        }

        val manifest = parseAndVerify(rawManifest, vaultKey)
            ?: return VaultReadResult.IntegrityFailed
        return if (verifyItemsAndPin(snapshot, manifest, pin)) {
            null
        } else {
            VaultReadResult.IntegrityFailed
        }
    }

    private fun checkFramingAndCount(bytes: ByteArray): Int? {
        if (bytes.size < FIXED_OVERHEAD_BYTES || bytes.size > MAX_MANIFEST_BYTES) {
            return null
        }
        for (i in MANIFEST_PREFIX.indices) {
            if (bytes[i] != MANIFEST_PREFIX[i]) return null
        }
        val count = readBe32Unsigned(bytes, 56)
        if (bytes.size.toLong() != FIXED_OVERHEAD_BYTES.toLong() + count * ENTRY_BYTES.toLong()) {
            return null
        }
        return count.toInt()
    }

    private fun parseValidatedStructure(
        bytes: ByteArray,
        count: Int,
        expectedKeyFp: ByteArray,
    ): VaultIntegrityManifest? {
        val keyFp = bytes.copyOfRange(24, 40)
        if (!VaultCrypto.constantTimeEquals(keyFp, expectedKeyFp)) {
            return null
        }
        val counter = readBe64(bytes, 40) ?: return null
        val writtenAtMillis = readBe64(bytes, 48) ?: return null
        if (counter < 1L) return null

        val entries = ArrayList<VaultIntegrityManifestEntry>(count)
        var prevId = 0L
        var offset = HEADER_BYTES
        for (i in 0 until count) {
            val id = readBe64(bytes, offset) ?: return null
            offset += 8
            if (id < 1L || id <= prevId) return null
            prevId = id
            val digest = bytes.copyOfRange(offset, offset + DIGEST_BYTES)
            offset += DIGEST_BYTES
            entries.add(VaultIntegrityManifestEntry(id = id, digest = digest))
        }

        return VaultIntegrityManifest(
            keyFp = keyFp,
            counter = counter,
            writtenAtMillis = writtenAtMillis,
            entries = entries,
            rawBytes = bytes.copyOf(),
            headHash = headHash(bytes),
        )
    }

    private fun verifyItemsAndPin(
        snapshot: VaultAutofillSnapshot,
        manifest: VaultIntegrityManifest,
        pin: VaultIntegrityPin?,
    ): Boolean {
        if (manifest.counter != snapshot.counter) return false
        if (snapshot.items.size != manifest.entries.size) return false

        val expectedById = HashMap<Long, ByteArray>(manifest.entries.size)
        for (entry in manifest.entries) {
            expectedById[entry.id] = entry.digest
        }
        val seenIds = HashSet<Long>(snapshot.items.size)
        for (item in snapshot.items) {
            if (!seenIds.add(item.id)) return false
            val expectedDigest = expectedById[item.id] ?: return false
            val actualDigest = itemDigest(item) ?: return false
            if (!VaultCrypto.constantTimeEquals(actualDigest, expectedDigest)) {
                return false
            }
        }
        if (seenIds.size != expectedById.size) return false

        if (pin != null) {
            if (!VaultCrypto.constantTimeEquals(pin.keyFp, manifest.keyFp)) return false
            if (manifest.counter < pin.counter) return false
            if (manifest.counter == pin.counter &&
                !VaultCrypto.constantTimeEquals(manifest.headHash, pin.headHash)
            ) {
                return false
            }
        }
        return true
    }
}

/**
 * Native Android reader for Quark's shared encrypted autofill vault (#3597, #5486).
 *
 * Bridges the Android Keystore wrapped key file (`VaultKeyFile` in
 * `noBackupFilesDir/vault-keystore/`, #3595), the Android Keystore wrapped
 * head pin (`VaultIntegrityHeadFile` in `noBackupFilesDir/vault-head/`, #3617),
 * the shared ciphertext cache (`noBackupFilesDir/vault-autofill/<accountKey>.json`,
 * #3596), manifest + head-pin verification ([VaultIntegrity]), XChaCha20-Poly1305
 * item decryption ([VaultCrypto]), and host matching ([VaultHosts]).
 *
 * Never runs Argon2id, never contacts the Quark server, and never logs
 * plaintext secrets, passwords, usernames, or vault keys.
 */
object VaultAutofillReader {
    const val ANDROID_KEYSTORE = "AndroidKeyStore"
    const val KEY_ALIAS = "quark_vault_autofill_v1"
    const val HEAD_KEY_ALIAS = "quark_vault_head_v1"
    const val KEY_DIR = "vault-keystore"
    const val HEAD_DIR = "vault-head"
    const val AUTOFILL_CACHE_DIR = "vault-autofill"
    const val AES_GCM_TRANSFORMATION = "AES/GCM/NoPadding"
    const val GCM_TAG_BITS = 128

    /** Directory holding per-account Android Keystore wrapped vault key files. */
    fun keyDirectory(context: Context): File = File(context.noBackupFilesDir, KEY_DIR)

    /** Directory holding per-account Android Keystore wrapped vault head-pin files. */
    fun headDirectory(context: Context): File = File(context.noBackupFilesDir, HEAD_DIR)

    /** Directory holding per-account shared autofill ciphertext snapshots. */
    fun cacheDirectory(context: Context): File = File(context.noBackupFilesDir, AUTOFILL_CACHE_DIR)

    /** Lists every valid cached `accountKey` present in [cacheDir]. */
    fun listCachedAccountKeys(cacheDir: File): List<String> {
        val files = cacheDir.listFiles() ?: return emptyList()
        return files.mapNotNull { file ->
            if (!file.isFile || !file.name.endsWith(".json")) return@mapNotNull null
            val stem = file.name.removeSuffix(".json")
            if (VaultCrypto.isValidAccountKey(stem)) stem else null
        }.sorted()
    }

    /** Reads and parses `<accountKey>.json` from [cacheDir], or returns `null`. */
    fun readSnapshot(cacheDir: File, accountKey: String): VaultAutofillSnapshot? {
        if (!VaultCrypto.isValidAccountKey(accountKey)) return null
        val file = File(cacheDir, "$accountKey.json")
        if (!file.isFile) return null
        val raw = try {
            file.readText(Charsets.UTF_8)
        } catch (_: IOException) {
            return null
        }
        return VaultAutofillSnapshot.decode(raw)
    }

    /**
     * Reads and unwraps [accountKey]'s non-biometric 65-byte vault head pin
     * from `noBackupFilesDir/vault-head/` under `AndroidKeyStore` alias
     * [HEAD_KEY_ALIAS] (#5486).
     */
    fun readHeadPin(context: Context, accountKey: String): VaultHeadPinReadResult =
        readHeadPin(headDirectory(context), accountKey, ::loadExistingHeadKeystoreKey)

    /**
     * Unwraps [accountKey]'s head pin from [headDir] using [secretKeyProvider],
     * failing closed with [VaultHeadPinReadResult.Corrupt] if a file is present
     * on disk yet cannot be authenticated or decoded.
     */
    fun readHeadPin(
        headDir: File,
        accountKey: String,
        secretKeyProvider: () -> SecretKey?,
    ): VaultHeadPinReadResult {
        val file = VaultIntegrityHeadFile.fileFor(headDir, accountKey)
            ?: return VaultHeadPinReadResult.Corrupt
        if (!file.exists()) {
            return VaultHeadPinReadResult.Absent
        }
        val record = VaultIntegrityHeadFile.read(headDir, accountKey)
            ?: return VaultHeadPinReadResult.Corrupt
        val secretKey = secretKeyProvider()
            ?: return VaultHeadPinReadResult.Corrupt
        return try {
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION).apply {
                init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(GCM_TAG_BITS, record.iv))
                updateAAD(VaultIntegrityHeadFile.aad(accountKey))
            }
            val plaintext = cipher.doFinal(record.ciphertext)
            val pin = VaultIntegrityPin.decode(plaintext)
                ?: return VaultHeadPinReadResult.Corrupt
            VaultHeadPinReadResult.Present(pin)
        } catch (_: Exception) {
            VaultHeadPinReadResult.Corrupt
        }
    }

    /**
     * Loads [accountKey]'s wrapped key record from `noBackupFilesDir/vault-keystore/`
     * and initializes an `AndroidKeyStore` `AES/GCM/NoPadding` decrypt [Cipher]
     * ready to pass into `BiometricPrompt.CryptoObject(cipher)`.
     */
    fun prepareKeyDecrypt(context: Context, accountKey: String): VaultKeyPrepareResult {
        if (!VaultCrypto.isValidAccountKey(accountKey)) {
            return VaultKeyPrepareResult.Unavailable
        }
        val record = VaultKeyFile.read(keyDirectory(context), accountKey)
            ?: return VaultKeyPrepareResult.Unavailable
        val secretKey = loadExistingKeystoreKey()
            ?: return VaultKeyPrepareResult.Invalidated
        return try {
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION).apply {
                init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(GCM_TAG_BITS, record.iv))
            }
            VaultKeyPrepareResult.Ready(accountKey, record, cipher)
        } catch (_: KeyPermanentlyInvalidatedException) {
            VaultKeyPrepareResult.Invalidated
        } catch (_: InvalidKeyException) {
            VaultKeyPrepareResult.Invalidated
        } catch (_: GeneralSecurityException) {
            VaultKeyPrepareResult.Failed
        }
    }

    /**
     * Unwraps the 32-byte vault key from [record] using an
     * [authenticatedCipher] after biometric authentication (binding
     * `VaultKeyFile.aad`), and verifies the unwrapped key's BLAKE2b
     * fingerprint matches [record.fingerprint].
     *
     * The caller must zero the returned [ByteArray] via [VaultCrypto.wipe].
     */
    fun unwrapVaultKey(
        accountKey: String,
        record: VaultKeyFile.Record,
        authenticatedCipher: Cipher,
    ): ByteArray? {
        if (!VaultCrypto.isValidAccountKey(accountKey)) return null
        var plaintext: ByteArray? = null
        return try {
            authenticatedCipher.updateAAD(VaultKeyFile.aad(accountKey, record.fingerprint))
            plaintext = authenticatedCipher.doFinal(record.ciphertext)
            if (plaintext.size != VaultCrypto.KEY_BYTES) {
                VaultCrypto.wipe(plaintext)
                return null
            }
            val computedFingerprint = VaultCrypto.fingerprint(plaintext)
            if (!VaultCrypto.constantTimeEquals(computedFingerprint, record.fingerprint)) {
                VaultCrypto.wipe(plaintext)
                return null
            }
            val result = plaintext
            plaintext = null
            result
        } catch (_: GeneralSecurityException) {
            null
        } catch (_: IllegalArgumentException) {
            null
        } finally {
            VaultCrypto.wipe(plaintext)
        }
    }

    /**
     * Verifies [snapshot]'s fingerprint, signed manifest, sorted item digests,
     * and [headPinResult] under [vaultKey], then opens every `formatVersion == 1`
     * item (#5486).
     *
     * Fails closed with [VaultReadResult.FingerprintMismatch] or
     * [VaultReadResult.IntegrityFailed] before decrypting any item if
     * verification fails. Items with an unsupported `formatVersion` (that were
     * validly authenticated in the manifest) or malformed JSON are skipped.
     */
    fun openSnapshot(
        snapshot: VaultAutofillSnapshot,
        vaultKey: ByteArray,
        headPin: VaultIntegrityPin? = null,
    ): VaultReadResult = openSnapshot(
        snapshot = snapshot,
        vaultKey = vaultKey,
        headPinResult = if (headPin == null) {
            VaultHeadPinReadResult.Absent
        } else {
            VaultHeadPinReadResult.Present(headPin)
        },
    )

    /**
     * Opens [snapshot] with [vaultKey] after verifying [headPinResult] (#5486).
     */
    fun openSnapshot(
        snapshot: VaultAutofillSnapshot,
        vaultKey: ByteArray,
        headPinResult: VaultHeadPinReadResult,
    ): VaultReadResult {
        VaultIntegrity.verifySnapshot(snapshot, vaultKey, headPinResult)?.let { failure ->
            return failure
        }

        val opened = ArrayList<VaultOpenedItem>()
        for (item in snapshot.items) {
            if (item.formatVersion != VaultCrypto.FORMAT_VERSION) continue
            val plaintext = VaultCrypto.openItem(
                ciphertext = item.ciphertext,
                nonce = item.nonce,
                formatVersion = item.formatVersion,
                vaultKey = vaultKey,
            ) ?: continue
            try {
                val decoded = VaultItemData.decode(plaintext)
                if (decoded != null) {
                    opened.add(VaultOpenedItem(id = item.id, data = decoded))
                }
            } finally {
                VaultCrypto.wipe(plaintext)
            }
        }
        return VaultReadResult.Success(snapshot, opened)
    }

    /**
     * Verifies and opens [snapshot] with [vaultKey] and returns login entries
     * matching [url].
     */
    fun matchingEntries(
        snapshot: VaultAutofillSnapshot,
        vaultKey: ByteArray,
        url: String,
        headPin: VaultIntegrityPin? = null,
    ): VaultReadResult = matchingEntries(
        snapshot = snapshot,
        vaultKey = vaultKey,
        url = url,
        headPinResult = if (headPin == null) {
            VaultHeadPinReadResult.Absent
        } else {
            VaultHeadPinReadResult.Present(headPin)
        },
    )

    /**
     * Verifies and opens [snapshot] with [vaultKey] and [headPinResult],
     * returning login entries matching [url].
     */
    fun matchingEntries(
        snapshot: VaultAutofillSnapshot,
        vaultKey: ByteArray,
        url: String,
        headPinResult: VaultHeadPinReadResult,
    ): VaultReadResult {
        val opened = openSnapshot(snapshot, vaultKey, headPinResult)
        if (opened !is VaultReadResult.Success) return opened
        return VaultReadResult.Success(
            snapshot = opened.snapshot,
            items = opened.items.filter { VaultHosts.matches(url, it.data) },
        )
    }

    /**
     * Reads [accountKey]'s cached snapshot from [cacheDir], checks its
     * fingerprint against [record.fingerprint], unwraps the vault key using
     * [authenticatedCipher], verifies the manifest and [headPinResult],
     * decrypts matching entries for [url], and zeroes the vault key before
     * returning.
     */
    fun readAndMatch(
        cacheDir: File,
        accountKey: String,
        record: VaultKeyFile.Record,
        authenticatedCipher: Cipher,
        url: String,
        headPinResult: VaultHeadPinReadResult = VaultHeadPinReadResult.Absent,
    ): VaultReadResult {
        if (!VaultCrypto.isValidAccountKey(accountKey)) {
            return VaultReadResult.Unavailable
        }
        val file = File(cacheDir, "$accountKey.json")
        if (!file.isFile) return VaultReadResult.Unavailable
        val raw = try {
            file.readText(Charsets.UTF_8)
        } catch (_: IOException) {
            return VaultReadResult.Failed
        }
        val snapshot = VaultAutofillSnapshot.decode(raw)
            ?: return VaultReadResult.MalformedCache

        if (!VaultCrypto.constantTimeEquals(record.fingerprint, snapshot.keyFingerprint)) {
            return VaultReadResult.FingerprintMismatch
        }

        val vaultKey = unwrapVaultKey(accountKey, record, authenticatedCipher)
            ?: return VaultReadResult.Failed
        return try {
            matchingEntries(snapshot, vaultKey, url, headPinResult)
        } finally {
            VaultCrypto.wipe(vaultKey)
        }
    }

    private fun loadExistingKeystoreKey(): SecretKey? = try {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        keyStore.getKey(KEY_ALIAS, null) as? SecretKey
    } catch (_: Exception) {
        null
    }

    private fun loadExistingHeadKeystoreKey(): SecretKey? = try {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        keyStore.getKey(HEAD_KEY_ALIAS, null) as? SecretKey
    } catch (_: Exception) {
        null
    }
}
