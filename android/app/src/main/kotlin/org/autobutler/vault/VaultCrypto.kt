// cspell:ignore chacha hchacha xchacha blake ushr irtf cfrg Conscrypt abfb
package org.autobutler.vault

import org.autobutler.VaultKeyFile
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Arrays
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Result of sealing a vault item with [VaultCrypto.sealItem].
 */
class SealedVaultItem(
    val ciphertext: ByteArray,
    val nonce: ByteArray,
    val formatVersion: Int = VaultCrypto.FORMAT_VERSION,
)

/**
 * Native Android vault cryptographic primitives pinned to
 * `lib/services/account_crypto.dart` by `test/testdata/vault_autofill_vectors.json`
 * (#3597).
 *
 * Uses only platform crypto (`javax.crypto.Cipher` `"ChaCha20-Poly1305"` with
 * HChaCha20 subkey derivation per `draft-irtf-cfrg-xchacha`, `SHA-256` via
 * `MessageDigest`, and RFC 7693 keyed BLAKE2b-128 for vault key fingerprints)
 * with zero third-party dependencies.
 *
 * `"ChaCha20-Poly1305"` is built into Android's Conscrypt provider on API 28+
 * (biometric vault unlock itself requires API 29+) and OpenJDK 11+. Every
 * decryption operation fails closed, returning `null` on wrong key, tampered
 * ciphertext or tag, invalid nonce length, unsupported `formatVersion`, or
 * unavailable cipher. Plaintext secrets and keys are never logged.
 */
object VaultCrypto {
    /** Plaintext layout version supported by this reader (`VaultItemData.formatVersion`). */
    const val FORMAT_VERSION = 1

    /** Length in bytes of a vault key and a vault wrap key. */
    const val KEY_BYTES = 32

    /** Length in bytes of an XChaCha20-Poly1305 nonce. */
    const val NONCE_BYTES = 24

    /** Length in bytes of a Poly1305 authentication tag. */
    const val TAG_BYTES = 16

    /** Length in bytes of a vault key's keyed BLAKE2b fingerprint. */
    const val FINGERPRINT_BYTES = 16

    /** Length in bytes of BLAKE2b-256 manifest keys, MACs, item digests, and head hashes. */
    const val DIGEST_BYTES = 32

    private const val AEAD_ALGORITHM = "ChaCha20-Poly1305"
    private const val KEY_ALGORITHM = "ChaCha20"
    private val EMPTY_KEY = ByteArray(0)
    private val ITEM_AD_PREFIX = "quark-vault-item-v1".toByteArray(Charsets.UTF_8)
    private val FINGERPRINT_MESSAGE = "quark-vault-key-fingerprint-v1".toByteArray(Charsets.UTF_8)
    private val MANIFEST_KEY_MESSAGE = "quark-vault-manifest-key-v1".toByteArray(Charsets.UTF_8)
    private val SECURE_RANDOM = SecureRandom()

    // RFC 7693 BLAKE2b initialization vector.
    private val BLAKE2B_IV = longArrayOf(
        0x6a09e667f3bcc908UL.toLong(),
        0xbb67ae8584caa73bUL.toLong(),
        0x3c6ef372fe94f82bUL.toLong(),
        0xa54ff53a5f1d36f1UL.toLong(),
        0x510e527fade682d1UL.toLong(),
        0x9b05688c2b3e6c1fUL.toLong(),
        0x1f83d9abfb41bd6bUL.toLong(),
        0x5be0cd19137e2179UL.toLong(),
    )

    private val BLAKE2B_SIGMA = arrayOf(
        intArrayOf(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15),
        intArrayOf(14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3),
        intArrayOf(11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4),
        intArrayOf(7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8),
        intArrayOf(9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13),
        intArrayOf(2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9),
        intArrayOf(12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11),
        intArrayOf(13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10),
        intArrayOf(6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5),
        intArrayOf(10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0),
    )

    private const val BASE64_ALPHABET =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

    private val BASE64_DECODE = IntArray(128) { -1 }.apply {
        for (i in BASE64_ALPHABET.indices) {
            this[BASE64_ALPHABET[i].code] = i
        }
    }

    /**
     * Opens `nonce (24 bytes) || XChaCha20-Poly1305(secret)` under [wrapKey]
     * (`AccountCrypto.unwrapVaultKey` / `unwrapWithKey`). Returns `null` if
     * authentication fails or the input is malformed.
     */
    fun unwrapVaultKey(wrapped: ByteArray, wrapKey: ByteArray): ByteArray? {
        if (wrapped.size < NONCE_BYTES + TAG_BYTES) return null
        val nonce = wrapped.copyOfRange(0, NONCE_BYTES)
        val ciphertext = wrapped.copyOfRange(NONCE_BYTES, wrapped.size)
        return openXChaCha20Poly1305(ciphertext, nonce, wrapKey, null)
    }

    /**
     * Opens one encrypted vault item (`AccountCrypto.decryptVaultItem`):
     * XChaCha20-Poly1305 with additional data
     * `utf8("quark-vault-item-v1") || 0x00 || formatVersion`.
     *
     * Any [formatVersion] other than [FORMAT_VERSION] (1) is rejected as `null`.
     */
    fun openItem(
        ciphertext: ByteArray,
        nonce: ByteArray,
        formatVersion: Int,
        vaultKey: ByteArray,
    ): ByteArray? {
        if (formatVersion != FORMAT_VERSION) return null
        return openXChaCha20Poly1305(ciphertext, nonce, vaultKey, itemAd(formatVersion))
    }

    /**
     * Seals [plaintext] as a version 1 vault item (`AccountCrypto.encryptVaultItem`)
     * under a fresh random 24-byte nonce unless [nonce] is supplied.
     */
    fun sealItem(
        plaintext: ByteArray,
        vaultKey: ByteArray,
        nonce: ByteArray = randomNonce(),
    ): SealedVaultItem {
        require(vaultKey.size == KEY_BYTES) { "vault key must be $KEY_BYTES bytes" }
        require(nonce.size == NONCE_BYTES) { "nonce must be $NONCE_BYTES bytes" }
        val subkey = hChaCha20(vaultKey, nonce.copyOfRange(0, 16))
        try {
            val ietfNonce = ByteArray(12)
            System.arraycopy(nonce, 16, ietfNonce, 4, 8)
            val cipher = Cipher.getInstance(AEAD_ALGORITHM)
            cipher.init(
                Cipher.ENCRYPT_MODE,
                SecretKeySpec(subkey, KEY_ALGORITHM),
                IvParameterSpec(ietfNonce),
            )
            cipher.updateAAD(itemAd(FORMAT_VERSION))
            val ciphertext = cipher.doFinal(plaintext)
            return SealedVaultItem(ciphertext, nonce.copyOf(), FORMAT_VERSION)
        } finally {
            wipe(subkey)
        }
    }

    /**
     * Computes the 16-byte keyed BLAKE2b-128 fingerprint of a 32-byte [vaultKey]
     * (`AccountCrypto.vaultKeyFingerprint`).
     */
    fun fingerprint(vaultKey: ByteArray): ByteArray {
        require(vaultKey.size == KEY_BYTES) { "vault key must be $KEY_BYTES bytes" }
        return blake2b(FINGERPRINT_BYTES, vaultKey, FINGERPRINT_MESSAGE)
    }

    /**
     * Derives the 32-byte manifest MAC key from [vaultKey]
     * (`BLAKE2b-256(key = vaultKey, message = "quark-vault-manifest-key-v1")`,
     * #5486). Caller must zero the returned array via [wipe] when done.
     */
    fun manifestKey(vaultKey: ByteArray): ByteArray {
        require(vaultKey.size == KEY_BYTES) { "vault key must be $KEY_BYTES bytes" }
        return blake2b(DIGEST_BYTES, vaultKey, MANIFEST_KEY_MESSAGE)
    }

    /**
     * Computes the 32-byte keyed BLAKE2b-256 MAC of [body] under the derived
     * manifest key for [vaultKey] (`AccountCryptoVaultIntegrityHasher.manifestMac`,
     * #5486), wiping the intermediate key immediately.
     */
    fun manifestMac(body: ByteArray, vaultKey: ByteArray): ByteArray {
        val derivedKey = manifestKey(vaultKey)
        return try {
            blake2b(DIGEST_BYTES, derivedKey, body)
        } finally {
            wipe(derivedKey)
        }
    }

    /**
     * Computes an unkeyed 32-byte BLAKE2b-256 digest of [message] (#5486).
     */
    fun hash256(message: ByteArray): ByteArray = blake2b(DIGEST_BYTES, EMPTY_KEY, message)

    /**
     * Deterministic opaque account identifier matching Dart's
     * `vaultBiometricAccountKey` and `VaultAutofillCache.accountKey`:
     * `acct_<hex(sha256(normalizedHost + "\0" + username))>`.
     */
    fun accountKey(host: String?, username: String?): String? {
        if (host == null || username == null) return null
        val trimmedHost = host.trim().lowercase()
        val normalizedHost = trimmedHost.trimEnd('/')
        val effectiveHost = normalizedHost.ifEmpty { trimmedHost }
        if (effectiveHost.isEmpty() || username.isEmpty()) return null
        val digest = MessageDigest.getInstance("SHA-256").apply {
            update(effectiveHost.toByteArray(Charsets.UTF_8))
            update(0)
            update(username.toByteArray(Charsets.UTF_8))
        }.digest()
        val hex = StringBuilder(digest.size * 2)
        for (b in digest) {
            val unsigned = b.toInt() and 0xff
            hex.append(HEX_CHARS[unsigned ushr 4])
            hex.append(HEX_CHARS[unsigned and 0x0f])
        }
        return "acct_$hex"
    }

    /** Whether [accountKey] matches `acct_<64 lowercase hex>`. */
    fun isValidAccountKey(accountKey: String): Boolean = VaultKeyFile.isValidAccountKey(accountKey)

    /** Constant-time byte array equality. */
    fun constantTimeEquals(a: ByteArray, b: ByteArray): Boolean = MessageDigest.isEqual(a, b)

    /** Overwrites every byte of [bytes] with zero. */
    fun wipe(bytes: ByteArray?) {
        bytes?.let { Arrays.fill(it, 0.toByte()) }
    }

    /**
     * Derives the 32-byte XChaCha20 subkey `HChaCha20(key, nonce16)` per
     * `draft-irtf-cfrg-xchacha`.
     */
    fun hChaCha20(key: ByteArray, nonce16: ByteArray): ByteArray {
        require(key.size == KEY_BYTES) { "key must be $KEY_BYTES bytes" }
        require(nonce16.size == 16) { "HChaCha20 nonce must be 16 bytes" }

        val state = IntArray(16)
        try {
            // "expand 32-byte k"
            state[0] = 0x61707865
            state[1] = 0x3320646e
            state[2] = 0x79622d32
            state[3] = 0x6b206574
            for (i in 0 until 8) {
                state[4 + i] = loadLE32(key, i * 4)
            }
            for (i in 0 until 4) {
                state[12 + i] = loadLE32(nonce16, i * 4)
            }
            repeat(10) {
                quarterRound(state, 0, 4, 8, 12)
                quarterRound(state, 1, 5, 9, 13)
                quarterRound(state, 2, 6, 10, 14)
                quarterRound(state, 3, 7, 11, 15)

                quarterRound(state, 0, 5, 10, 15)
                quarterRound(state, 1, 6, 11, 12)
                quarterRound(state, 2, 7, 8, 13)
                quarterRound(state, 3, 4, 9, 14)
            }
            val out = ByteArray(KEY_BYTES)
            for (i in 0 until 4) {
                storeLE32(state[i], out, i * 4)
                storeLE32(state[12 + i], out, 16 + i * 4)
            }
            return out
        } finally {
            Arrays.fill(state, 0)
        }
    }

    /**
     * Decodes standard RFC 4648 base64 (ignoring ASCII whitespace), returning
     * `null` for malformed input. Works on Android API 24+ and plain JVM tests.
     */
    fun decodeBase64(encoded: String): ByteArray? {
        val clean = StringBuilder(encoded.length)
        for (ch in encoded) {
            if (ch == ' ' || ch == '\n' || ch == '\r' || ch == '\t') continue
            clean.append(ch)
        }
        val len = clean.length
        if (len == 0) return ByteArray(0)
        if (len % 4 != 0) return null

        var padding = 0
        if (clean[len - 1] == '=') padding++
        if (clean[len - 2] == '=') padding++

        val outLen = (len / 4) * 3 - padding
        val out = ByteArray(outLen)
        var outIndex = 0
        var i = 0
        while (i < len) {
            val c0 = base64Value(clean[i])
            val c1 = base64Value(clean[i + 1])
            if (c0 < 0 || c1 < 0) return null

            val isLast = i + 4 == len
            val ch2 = clean[i + 2]
            val ch3 = clean[i + 3]

            if (isLast && padding == 2) {
                if (ch2 != '=' || ch3 != '=') return null
                if ((c1 and 0x0f) != 0) return null
                out[outIndex++] = ((c0 shl 2) or (c1 ushr 4)).toByte()
            } else if (isLast && padding == 1) {
                val c2 = base64Value(ch2)
                if (c2 < 0 || ch3 != '=') return null
                if ((c2 and 0x03) != 0) return null
                out[outIndex++] = ((c0 shl 2) or (c1 ushr 4)).toByte()
                out[outIndex++] = (((c1 and 0x0f) shl 4) or (c2 ushr 2)).toByte()
            } else {
                val c2 = base64Value(ch2)
                val c3 = base64Value(ch3)
                if (c2 < 0 || c3 < 0) return null
                out[outIndex++] = ((c0 shl 2) or (c1 ushr 4)).toByte()
                out[outIndex++] = (((c1 and 0x0f) shl 4) or (c2 ushr 2)).toByte()
                out[outIndex++] = (((c2 and 0x03) shl 6) or c3).toByte()
            }
            i += 4
        }
        return out
    }

    /** Encodes [bytes] as standard padded RFC 4648 base64. */
    fun encodeBase64(bytes: ByteArray): String {
        if (bytes.isEmpty()) return ""
        val out = StringBuilder(((bytes.size + 2) / 3) * 4)
        var i = 0
        while (i < bytes.size) {
            val b0 = bytes[i].toInt() and 0xff
            val remaining = bytes.size - i
            if (remaining >= 3) {
                val b1 = bytes[i + 1].toInt() and 0xff
                val b2 = bytes[i + 2].toInt() and 0xff
                out.append(BASE64_ALPHABET[b0 ushr 2])
                out.append(BASE64_ALPHABET[((b0 and 0x03) shl 4) or (b1 ushr 4)])
                out.append(BASE64_ALPHABET[((b1 and 0x0f) shl 2) or (b2 ushr 6)])
                out.append(BASE64_ALPHABET[b2 and 0x3f])
            } else if (remaining == 2) {
                val b1 = bytes[i + 1].toInt() and 0xff
                out.append(BASE64_ALPHABET[b0 ushr 2])
                out.append(BASE64_ALPHABET[((b0 and 0x03) shl 4) or (b1 ushr 4)])
                out.append(BASE64_ALPHABET[(b1 and 0x0f) shl 2])
                out.append('=')
            } else {
                out.append(BASE64_ALPHABET[b0 ushr 2])
                out.append(BASE64_ALPHABET[(b0 and 0x03) shl 4])
                out.append("==")
            }
            i += 3
        }
        return out.toString()
    }

    private fun openXChaCha20Poly1305(
        ciphertext: ByteArray,
        nonce: ByteArray,
        key: ByteArray,
        additionalData: ByteArray?,
    ): ByteArray? {
        if (key.size != KEY_BYTES || nonce.size != NONCE_BYTES || ciphertext.size < TAG_BYTES) {
            return null
        }
        val subkey = hChaCha20(key, nonce.copyOfRange(0, 16))
        try {
            val ietfNonce = ByteArray(12)
            System.arraycopy(nonce, 16, ietfNonce, 4, 8)
            val cipher = Cipher.getInstance(AEAD_ALGORITHM)
            cipher.init(
                Cipher.DECRYPT_MODE,
                SecretKeySpec(subkey, KEY_ALGORITHM),
                IvParameterSpec(ietfNonce),
            )
            if (additionalData != null && additionalData.isNotEmpty()) {
                cipher.updateAAD(additionalData)
            }
            return cipher.doFinal(ciphertext)
        } catch (_: GeneralSecurityException) {
            return null
        } catch (_: IllegalArgumentException) {
            return null
        } finally {
            wipe(subkey)
        }
    }

    private fun itemAd(formatVersion: Int): ByteArray =
        ByteArray(ITEM_AD_PREFIX.size + 2).apply {
            System.arraycopy(ITEM_AD_PREFIX, 0, this, 0, ITEM_AD_PREFIX.size)
            this[ITEM_AD_PREFIX.size] = 0
            this[ITEM_AD_PREFIX.size + 1] = formatVersion.toByte()
        }

    private fun randomNonce(): ByteArray = ByteArray(NONCE_BYTES).also { SECURE_RANDOM.nextBytes(it) }

    private fun quarterRound(x: IntArray, a: Int, b: Int, c: Int, d: Int) {
        x[a] += x[b]
        x[d] = Integer.rotateLeft(x[d] xor x[a], 16)
        x[c] += x[d]
        x[b] = Integer.rotateLeft(x[b] xor x[c], 12)
        x[a] += x[b]
        x[d] = Integer.rotateLeft(x[d] xor x[a], 8)
        x[c] += x[d]
        x[b] = Integer.rotateLeft(x[b] xor x[c], 7)
    }

    private fun loadLE32(bytes: ByteArray, offset: Int): Int =
        (bytes[offset].toInt() and 0xff) or
            ((bytes[offset + 1].toInt() and 0xff) shl 8) or
            ((bytes[offset + 2].toInt() and 0xff) shl 16) or
            ((bytes[offset + 3].toInt() and 0xff) shl 24)

    private fun storeLE32(value: Int, out: ByteArray, offset: Int) {
        out[offset] = (value and 0xff).toByte()
        out[offset + 1] = ((value ushr 8) and 0xff).toByte()
        out[offset + 2] = ((value ushr 16) and 0xff).toByte()
        out[offset + 3] = ((value ushr 24) and 0xff).toByte()
    }

    private fun loadLE64(bytes: ByteArray, offset: Int): Long {
        var result = 0L
        for (i in 0 until 8) {
            result = result or ((bytes[offset + i].toLong() and 0xffL) shl (i * 8))
        }
        return result
    }

    private fun blake2b(outLen: Int, key: ByteArray, message: ByteArray): ByteArray {
        val h = BLAKE2B_IV.copyOf()
        val keyBlockSize = if (key.isNotEmpty()) 128 else 0
        val stream = ByteArray(keyBlockSize + message.size)
        val block = ByteArray(128)
        try {
            h[0] = h[0] xor (0x01010000L xor (key.size.toLong() shl 8) xor outLen.toLong())
            if (key.isNotEmpty()) {
                System.arraycopy(key, 0, stream, 0, key.size)
            }
            System.arraycopy(message, 0, stream, keyBlockSize, message.size)

            if (stream.isEmpty()) {
                blake2bCompress(h, block, 0L, isLast = true)
            } else {
                var offset = 0
                while (offset + 128 < stream.size) {
                    System.arraycopy(stream, offset, block, 0, 128)
                    offset += 128
                    blake2bCompress(h, block, offset.toLong(), isLast = false)
                }
                Arrays.fill(block, 0)
                val remaining = stream.size - offset
                System.arraycopy(stream, offset, block, 0, remaining)
                blake2bCompress(h, block, stream.size.toLong(), isLast = true)
            }

            val out = ByteArray(outLen)
            for (i in 0 until outLen) {
                val word = h[i / 8]
                out[i] = ((word ushr ((i % 8) * 8)) and 0xffL).toByte()
            }
            return out
        } finally {
            Arrays.fill(h, 0L)
            wipe(stream)
            wipe(block)
        }
    }

    private fun blake2bCompress(h: LongArray, block: ByteArray, t: Long, isLast: Boolean) {
        val v = LongArray(16)
        val m = LongArray(16)
        try {
            System.arraycopy(h, 0, v, 0, 8)
            System.arraycopy(BLAKE2B_IV, 0, v, 8, 8)
            v[12] = v[12] xor t
            if (isLast) {
                v[14] = v[14] xor -1L
            }
            for (i in 0 until 16) {
                m[i] = loadLE64(block, i * 8)
            }
            for (r in 0 until 12) {
                val s = BLAKE2B_SIGMA[r % 10]
                blake2bG(v, 0, 4, 8, 12, m[s[0]], m[s[1]])
                blake2bG(v, 1, 5, 9, 13, m[s[2]], m[s[3]])
                blake2bG(v, 2, 6, 10, 14, m[s[4]], m[s[5]])
                blake2bG(v, 3, 7, 11, 15, m[s[6]], m[s[7]])
                blake2bG(v, 0, 5, 10, 15, m[s[8]], m[s[9]])
                blake2bG(v, 1, 6, 11, 12, m[s[10]], m[s[11]])
                blake2bG(v, 2, 7, 8, 13, m[s[12]], m[s[13]])
                blake2bG(v, 3, 4, 9, 14, m[s[14]], m[s[15]])
            }
            for (i in 0 until 8) {
                h[i] = h[i] xor v[i] xor v[i + 8]
            }
        } finally {
            Arrays.fill(v, 0L)
            Arrays.fill(m, 0L)
        }
    }

    private fun blake2bG(v: LongArray, a: Int, b: Int, c: Int, d: Int, x: Long, y: Long) {
        v[a] = v[a] + v[b] + x
        v[d] = java.lang.Long.rotateRight(v[d] xor v[a], 32)
        v[c] = v[c] + v[d]
        v[b] = java.lang.Long.rotateRight(v[b] xor v[c], 24)
        v[a] = v[a] + v[b] + y
        v[d] = java.lang.Long.rotateRight(v[d] xor v[a], 16)
        v[c] = v[c] + v[d]
        v[b] = java.lang.Long.rotateRight(v[b] xor v[c], 63)
    }

    private fun base64Value(ch: Char): Int {
        val code = ch.code
        return if (code < BASE64_DECODE.size) BASE64_DECODE[code] else -1
    }

    private const val HEX_CHARS = "0123456789abcdef"
}
