package org.autobutler

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException

/**
 * Atomic file storage for an account's Android Keystore-wrapped vault key
 * (#3595).
 *
 * File layout (version 1, 77 bytes total):
 * - byte 0: format version (`1`)
 * - bytes 1..16: 16-byte keyed BLAKE2b vault key fingerprint (non-secret)
 * - bytes 17..28: 12-byte AES-256-GCM IV
 * - bytes 29..76: 48-byte AES-256-GCM ciphertext (32-byte key + 16-byte tag)
 *
 * The file lives in `Context.noBackupFilesDir`, and the plaintext vault key
 * never touches disk.
 */
object VaultKeyFile {
    const val VERSION: Byte = 1
    const val FINGERPRINT_BYTES = 16
    const val IV_BYTES = 12
    const val KEY_BYTES = 32
    const val GCM_TAG_BYTES = 16
    const val CIPHERTEXT_BYTES = KEY_BYTES + GCM_TAG_BYTES
    const val FILE_BYTES = 1 + FINGERPRINT_BYTES + IV_BYTES + CIPHERTEXT_BYTES

    private val ACCOUNT_KEY_REGEX = Regex("^acct_[0-9a-f]{64}$")
    private val AAD_PREFIX = "quark-vault-keystore-v1".toByteArray(Charsets.UTF_8)

    class Record(
        val fingerprint: ByteArray,
        val iv: ByteArray,
        val ciphertext: ByteArray,
    )

    fun isValidAccountKey(accountKey: String): Boolean = ACCOUNT_KEY_REGEX.matches(accountKey)

    /**
     * Additional authenticated data binding the wrapped vault key to its format
     * version, [accountKey], and [fingerprint] so files cannot be swapped
     * between accounts or have their header modified.
     */
    fun aad(accountKey: String, fingerprint: ByteArray): ByteArray {
        require(isValidAccountKey(accountKey)) { "invalid account key" }
        require(fingerprint.size == FINGERPRINT_BYTES) { "invalid fingerprint length" }
        val accountBytes = accountKey.toByteArray(Charsets.UTF_8)
        return ByteArrayOutputStream(AAD_PREFIX.size + 2 + accountBytes.size + 1 + fingerprint.size).apply {
            write(AAD_PREFIX)
            write(0)
            write(VERSION.toInt())
            write(accountBytes)
            write(0)
            write(fingerprint)
        }.toByteArray()
    }

    fun fileFor(dir: File, accountKey: String): File? {
        if (!isValidAccountKey(accountKey)) return null
        return File(dir, "$accountKey.bin")
    }

    fun exists(dir: File, accountKey: String): Boolean {
        val file = fileFor(dir, accountKey) ?: return false
        return file.isFile && file.length() == FILE_BYTES.toLong()
    }

    fun readFingerprint(dir: File, accountKey: String): ByteArray? = read(dir, accountKey)?.fingerprint

    fun read(dir: File, accountKey: String): Record? {
        val file = fileFor(dir, accountKey) ?: return null
        if (!file.isFile) return null
        val bytes = try {
            file.readBytes()
        } catch (_: IOException) {
            return null
        }
        if (bytes.size != FILE_BYTES || bytes[0] != VERSION) return null
        val fpStart = 1
        val ivStart = fpStart + FINGERPRINT_BYTES
        val ctStart = ivStart + IV_BYTES
        return Record(
            fingerprint = bytes.copyOfRange(fpStart, ivStart),
            iv = bytes.copyOfRange(ivStart, ctStart),
            ciphertext = bytes.copyOfRange(ctStart, FILE_BYTES),
        )
    }

    fun write(
        dir: File,
        accountKey: String,
        fingerprint: ByteArray,
        iv: ByteArray,
        ciphertext: ByteArray,
    ) {
        val target = fileFor(dir, accountKey) ?: throw IllegalArgumentException("invalid account key")
        require(fingerprint.size == FINGERPRINT_BYTES) { "invalid fingerprint length" }
        require(iv.size == IV_BYTES) { "invalid IV length" }
        require(ciphertext.size == CIPHERTEXT_BYTES) { "invalid ciphertext length" }

        if (!dir.exists() && !dir.mkdirs()) {
            throw IOException("could not create vault keystore directory")
        }
        val payload = ByteArray(FILE_BYTES)
        payload[0] = VERSION
        System.arraycopy(fingerprint, 0, payload, 1, FINGERPRINT_BYTES)
        System.arraycopy(iv, 0, payload, 1 + FINGERPRINT_BYTES, IV_BYTES)
        System.arraycopy(ciphertext, 0, payload, 1 + FINGERPRINT_BYTES + IV_BYTES, CIPHERTEXT_BYTES)

        val temp = File(dir, "${target.name}.tmp")
        temp.writeBytes(payload)
        if (!temp.renameTo(target)) {
            target.delete()
            if (!temp.renameTo(target)) {
                temp.delete()
                throw IOException("could not move wrapped vault key into place")
            }
        }
    }

    fun delete(dir: File, accountKey: String) {
        val target = fileFor(dir, accountKey) ?: return
        target.delete()
        File(dir, "${target.name}.tmp").delete()
    }

    fun deleteAll(dir: File) {
        dir.listFiles()?.forEach { it.delete() }
    }
}
