package org.autobutler.vault

import android.content.Context
import android.security.keystore.KeyPermanentlyInvalidatedException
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

    /** Key unwrapping or reading failed. */
    data object Failed : VaultReadResult()
}

/**
 * Native Android reader for Quark's shared encrypted autofill vault (#3597).
 *
 * Bridges the Android Keystore wrapped key file (`VaultKeyFile` in
 * `noBackupFilesDir/vault-keystore/`, #3595), the shared ciphertext cache
 * (`noBackupFilesDir/vault-autofill/<accountKey>.json`, #3596), XChaCha20-Poly1305
 * item decryption ([VaultCrypto]), and host matching ([VaultHosts]).
 *
 * Never runs Argon2id, never contacts the Quark server, and never logs
 * plaintext secrets, passwords, usernames, or vault keys.
 */
object VaultAutofillReader {
    const val ANDROID_KEYSTORE = "AndroidKeyStore"
    const val KEY_ALIAS = "quark_vault_autofill_v1"
    const val KEY_DIR = "vault-keystore"
    const val AUTOFILL_CACHE_DIR = "vault-autofill"
    const val AES_GCM_TRANSFORMATION = "AES/GCM/NoPadding"
    const val GCM_TAG_BITS = 128

    /** Directory holding per-account Android Keystore wrapped vault key files. */
    fun keyDirectory(context: Context): File = File(context.noBackupFilesDir, KEY_DIR)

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
     * Opens every `formatVersion == 1` item in [snapshot] using [vaultKey].
     *
     * Fails closed with [VaultReadResult.FingerprintMismatch] if [vaultKey]'s
     * BLAKE2b fingerprint disagrees with [snapshot.keyFingerprint]. Items with
     * unsupported `formatVersion` or corrupted ciphertext/JSON are skipped.
     */
    fun openSnapshot(snapshot: VaultAutofillSnapshot, vaultKey: ByteArray): VaultReadResult {
        if (snapshot.schema != VaultAutofillSnapshot.SCHEMA) {
            return VaultReadResult.MalformedCache
        }
        if (vaultKey.size != VaultCrypto.KEY_BYTES) {
            return VaultReadResult.FingerprintMismatch
        }
        val computedFingerprint = VaultCrypto.fingerprint(vaultKey)
        if (!VaultCrypto.constantTimeEquals(computedFingerprint, snapshot.keyFingerprint)) {
            return VaultReadResult.FingerprintMismatch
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
     * Opens [snapshot] with [vaultKey] and returns login entries matching [url].
     */
    fun matchingEntries(
        snapshot: VaultAutofillSnapshot,
        vaultKey: ByteArray,
        url: String,
    ): VaultReadResult {
        val opened = openSnapshot(snapshot, vaultKey)
        if (opened !is VaultReadResult.Success) return opened
        return VaultReadResult.Success(
            snapshot = opened.snapshot,
            items = opened.items.filter { VaultHosts.matches(url, it.data) },
        )
    }

    /**
     * Reads [accountKey]'s cached snapshot from [cacheDir], checks its
     * fingerprint against [record.fingerprint], unwraps the vault key using
     * [authenticatedCipher], decrypts matching entries for [url], and zeroes
     * the vault key before returning.
     */
    fun readAndMatch(
        cacheDir: File,
        accountKey: String,
        record: VaultKeyFile.Record,
        authenticatedCipher: Cipher,
        url: String,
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
            matchingEntries(snapshot, vaultKey, url)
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
}
