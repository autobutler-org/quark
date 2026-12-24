package org.autobutler

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException

/**
 * Atomic file storage for an account's Android Keystore-wrapped 65-byte vault
 * integrity head pin (#3617, #3703).
 *
 * File layout (version 1, 94 bytes total):
 * - byte 0: format version (`1`)
 * - bytes 1..12: 12-byte AES-256-GCM IV
 * - bytes 13..93: 81-byte AES-256-GCM ciphertext (65-byte head pin + 16-byte tag)
 *
 * Lives in `Context.noBackupFilesDir/vault-head/` so Android Auto Backup never
 * archives it and app uninstall deletes it cleanly. Works on all supported
 * Android versions (API 24+) without requiring biometrics.
 */
object VaultIntegrityHeadFile {
    const val VERSION: Byte = 1
    const val HEAD_BYTES = 65
    const val IV_BYTES = 12
    const val GCM_TAG_BYTES = 16
    const val CIPHERTEXT_BYTES = HEAD_BYTES + GCM_TAG_BYTES
    const val FILE_BYTES = 1 + IV_BYTES + CIPHERTEXT_BYTES

    private val AAD_PREFIX = "quark-vault-head-keystore-v1".toByteArray(Charsets.UTF_8)

    class Record(
        val iv: ByteArray,
        val ciphertext: ByteArray,
    )

    /**
     * Additional authenticated data binding the wrapped head pin to its format
     * version and [accountKey] so files cannot be swapped between accounts.
     */
    fun aad(accountKey: String): ByteArray {
        require(VaultKeyFile.isValidAccountKey(accountKey)) { "invalid account key" }
        val accountBytes = accountKey.toByteArray(Charsets.UTF_8)
        return ByteArrayOutputStream(AAD_PREFIX.size + 2 + accountBytes.size).apply {
            write(AAD_PREFIX)
            write(0)
            write(VERSION.toInt())
            write(accountBytes)
        }.toByteArray()
    }

    fun fileFor(dir: File, accountKey: String): File? {
        if (!VaultKeyFile.isValidAccountKey(accountKey)) return null
        return File(dir, "$accountKey.bin")
    }

    fun read(dir: File, accountKey: String): Record? {
        val file = fileFor(dir, accountKey) ?: return null
        if (!file.isFile) return null
        val bytes = try {
            file.readBytes()
        } catch (_: IOException) {
            return null
        }
        if (bytes.size != FILE_BYTES || bytes[0] != VERSION) return null
        return Record(
            iv = bytes.copyOfRange(1, 1 + IV_BYTES),
            ciphertext = bytes.copyOfRange(1 + IV_BYTES, FILE_BYTES),
        )
    }

    fun write(
        dir: File,
        accountKey: String,
        iv: ByteArray,
        ciphertext: ByteArray,
    ) {
        val target = fileFor(dir, accountKey) ?: throw IllegalArgumentException("invalid account key")
        require(iv.size == IV_BYTES) { "invalid IV length" }
        require(ciphertext.size == CIPHERTEXT_BYTES) { "invalid ciphertext length" }

        if (!dir.exists() && !dir.mkdirs()) {
            throw IOException("could not create vault head directory")
        }
        val payload = ByteArray(FILE_BYTES)
        payload[0] = VERSION
        System.arraycopy(iv, 0, payload, 1, IV_BYTES)
        System.arraycopy(ciphertext, 0, payload, 1 + IV_BYTES, CIPHERTEXT_BYTES)

        val temp = File(dir, "${target.name}.tmp")
        temp.writeBytes(payload)
        if (!temp.renameTo(target)) {
            target.delete()
            if (!temp.renameTo(target)) {
                temp.delete()
                throw IOException("could not move vault head pin into place")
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
