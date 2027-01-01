// cspell:ignore strongbox
package org.autobutler

import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.autobutler.vault.VaultIntegrityPin
import java.io.File
import java.io.IOException
import java.lang.ref.WeakReference
import java.security.GeneralSecurityException
import java.security.InvalidAlgorithmParameterException
import java.security.InvalidKeyException
import java.security.KeyStore
import java.util.Arrays
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec

/**
 * Caches each signed-in account's unwrapped 32-byte vault key behind a
 * hardware-backed Android Keystore AES-256-GCM key bound to per-use strong
 * biometrics (#3595), on the `org.autobutler/vault_keystore` channel.
 *
 * Uses the platform `android.hardware.biometrics.BiometricPrompt` (API 29+)
 * with a `CryptoObject`-bound cipher so no third-party dependency or
 * `FragmentActivity` is needed. A new or removed biometric enrollment
 * permanently invalidates the Keystore key; the channel then wipes the key
 * and wrapped files so the app falls back to the password.
 *
 * The plaintext vault key is never written to disk and never logged.
 */
object VaultKeystoreChannel {
    private const val CHANNEL = "org.autobutler/vault_keystore"
    private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    private const val KEY_ALIAS = "quark_vault_autofill_v1"
    private const val HEAD_KEY_ALIAS = "quark_vault_head_v1"
    private const val KEY_DIR = "vault-keystore"
    private const val HEAD_DIR = "vault-head"
    private const val AUTOFILL_CACHE_DIR = "vault-autofill"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val GCM_TAG_BITS = 128

    private var activityRef: WeakReference<Activity>? = null
    private val promptInFlight = AtomicBoolean(false)

    fun register(messenger: BinaryMessenger, activity: Activity) {
        activityRef = WeakReference(activity)
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            handle(call, result)
        }
    }

    fun detach() {
        activityRef = null
        promptInFlight.set(false)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val activity = activityRef?.get()
        if (activity == null || activity.isFinishing || activity.isDestroyed) {
            when (call.method) {
                "isAvailable", "hasKey" -> result.success(false)
                "readFingerprint", "deleteKey", "deleteAllKeys", "autofillCacheDirectory",
                "deleteHead", "deleteAllHeads" -> result.success(null)
                else -> result.error("unavailable", "activity unavailable", null)
            }
            return
        }

        val dir = keyDir(activity)
        when (call.method) {
            "isAvailable" -> {
                result.success(
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                        canAuthenticateStrong(activity) == BiometricManager.BIOMETRIC_SUCCESS,
                )
            }
            "hasKey" -> {
                val accountKey = call.argument<String>("accountKey")
                result.success(accountKey != null && VaultKeyFile.exists(dir, accountKey))
            }
            "readFingerprint" -> {
                val accountKey = call.argument<String>("accountKey")
                result.success(accountKey?.let { VaultKeyFile.readFingerprint(dir, it) })
            }
            "storeKey" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                    result.error("unavailable", "requires Android 10 or newer", null)
                    return
                }
                handleStoreKey(activity, dir, call, result)
            }
            "loadKey" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                    result.error("unavailable", "requires Android 10 or newer", null)
                    return
                }
                handleLoadKey(activity, dir, call, result)
            }
            "deleteKey" -> {
                val accountKey = call.argument<String>("accountKey")
                if (accountKey != null) {
                    VaultKeyFile.delete(dir, accountKey)
                }
                result.success(null)
            }
            "deleteAllKeys" -> {
                wipeKeystoreAndFiles(dir)
                result.success(null)
            }
            "autofillCacheDirectory" -> {
                val cacheDir = File(activity.noBackupFilesDir, AUTOFILL_CACHE_DIR)
                if (call.argument<Boolean>("create") == true && !cacheDir.exists()) {
                    cacheDir.mkdirs()
                }
                result.success(cacheDir.absolutePath)
            }
            "readHead" -> {
                val accountKey = call.argument<String>("accountKey")
                when (val outcome = readHeadPin(activity, accountKey)) {
                    is HeadPinReadOutcome.Absent -> result.success(null)
                    is HeadPinReadOutcome.Present -> result.success(outcome.bytes)
                    is HeadPinReadOutcome.Corrupt -> result.error("corrupt", outcome.message, null)
                    is HeadPinReadOutcome.StorageError -> result.error("storage_error", outcome.message, null)
                }
            }
            "writeHead" -> {
                val accountKey = call.argument<String>("accountKey")
                val head = call.argument<ByteArray>("head")
                if (accountKey == null ||
                    !VaultKeyFile.isValidAccountKey(accountKey) ||
                    head == null ||
                    head.size != VaultIntegrityHeadFile.HEAD_BYTES ||
                    VaultIntegrityPin.decode(head) == null
                ) {
                    result.error("corrupt", "invalid head pin", null)
                    return
                }
                try {
                    writeHeadPin(activity, accountKey, head)
                    result.success(null)
                } catch (_: Exception) {
                    result.error("storage_error", "could not store head pin", null)
                }
            }
            "deleteHead" -> {
                val accountKey = call.argument<String>("accountKey")
                if (accountKey != null) {
                    VaultIntegrityHeadFile.delete(headDir(activity), accountKey)
                }
                result.success(null)
            }
            "deleteAllHeads" -> {
                VaultIntegrityHeadFile.deleteAll(headDir(activity))
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun handleStoreKey(
        activity: Activity,
        dir: File,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val accountKey = call.argument<String>("accountKey")
        val rawKey = call.argument<ByteArray>("key")
        val fingerprint = call.argument<ByteArray>("fingerprint")
        if (accountKey == null ||
            !VaultKeyFile.isValidAccountKey(accountKey) ||
            rawKey == null ||
            rawKey.size != VaultKeyFile.KEY_BYTES ||
            fingerprint == null ||
            fingerprint.size != VaultKeyFile.FINGERPRINT_BYTES
        ) {
            rawKey?.let { Arrays.fill(it, 0) }
            result.error("failed", "invalid arguments", null)
            return
        }

        val keyCopy = rawKey.copyOf()
        Arrays.fill(rawKey, 0)

        if (canAuthenticateStrong(activity) != BiometricManager.BIOMETRIC_SUCCESS) {
            Arrays.fill(keyCopy, 0)
            result.error("unavailable", "biometrics unavailable", null)
            return
        }

        if (!promptInFlight.compareAndSet(false, true)) {
            Arrays.fill(keyCopy, 0)
            result.error("canceled", "prompt already active", null)
            return
        }

        val replied = AtomicBoolean(false)
        fun finishOnce(action: () -> Unit) {
            if (replied.compareAndSet(false, true)) {
                Arrays.fill(keyCopy, 0)
                promptInFlight.set(false)
                action()
            }
        }

        val cipher = try {
            initEncryptCipher(activity, dir)
        } catch (_: Exception) {
            finishOnce { result.error("unavailable", "hardware keystore unavailable", null) }
            return
        }
        if (cipher == null) {
            finishOnce { result.error("unavailable", "hardware keystore unavailable", null) }
            return
        }

        val title = call.argument<String>("promptTitle")?.takeIf { it.isNotEmpty() } ?: "Turn on biometric unlock"
        val subtitle = call.argument<String>("promptSubtitle")?.takeIf { it.isNotEmpty() }
            ?: "Confirm your face or fingerprint"
        val cancelLabel = call.argument<String>("cancelLabel")?.takeIf { it.isNotEmpty() } ?: "Cancel"

        val executor = activity.mainExecutor
        val builder = BiometricPrompt.Builder(activity)
            .setTitle(title)
            .setSubtitle(subtitle)
            .setNegativeButton(cancelLabel, executor) { _, _ ->
                finishOnce { result.error("canceled", "canceled", null) }
            }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
        }

        builder.build().authenticate(
            BiometricPrompt.CryptoObject(cipher),
            CancellationSignal(),
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(authResult: BiometricPrompt.AuthenticationResult) {
                    val authedCipher = authResult.cryptoObject?.cipher
                    if (authedCipher == null) {
                        finishOnce { result.error("failed", "missing crypto object", null) }
                        return
                    }
                    try {
                        authedCipher.updateAAD(VaultKeyFile.aad(accountKey, fingerprint))
                        val ciphertext = authedCipher.doFinal(keyCopy)
                        val iv = authedCipher.iv
                        VaultKeyFile.write(dir, accountKey, fingerprint, iv, ciphertext)
                        finishOnce { result.success(null) }
                    } catch (_: Exception) {
                        finishOnce { result.error("failed", "could not seal vault key", null) }
                    }
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    val code = mapAuthErrorCode(errorCode)
                    finishOnce { result.error(code, code, null) }
                }
            },
        )
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun handleLoadKey(
        activity: Activity,
        dir: File,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val accountKey = call.argument<String>("accountKey")
        if (accountKey == null || !VaultKeyFile.isValidAccountKey(accountKey)) {
            result.error("unavailable", "invalid account key", null)
            return
        }
        val record = VaultKeyFile.read(dir, accountKey)
        if (record == null) {
            result.error("unavailable", "no cached key", null)
            return
        }

        val canAuth = canAuthenticateStrong(activity)
        if (canAuth == BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED) {
            wipeKeystoreAndFiles(dir)
            result.error("invalidated", "biometrics removed", null)
            return
        }
        if (canAuth != BiometricManager.BIOMETRIC_SUCCESS) {
            result.error("unavailable", "biometrics unavailable", null)
            return
        }

        val secretKey = loadExistingKey()
        if (secretKey == null) {
            wipeKeystoreAndFiles(dir)
            result.error("invalidated", "keystore key missing", null)
            return
        }

        val cipher = try {
            Cipher.getInstance(TRANSFORMATION).apply {
                init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(GCM_TAG_BITS, record.iv))
            }
        } catch (_: KeyPermanentlyInvalidatedException) {
            wipeKeystoreAndFiles(dir)
            result.error("invalidated", "biometrics changed", null)
            return
        } catch (_: InvalidKeyException) {
            wipeKeystoreAndFiles(dir)
            result.error("invalidated", "keystore key invalidated", null)
            return
        } catch (_: Exception) {
            result.error("failed", "cipher initialization failed", null)
            return
        }

        if (!promptInFlight.compareAndSet(false, true)) {
            result.error("canceled", "prompt already active", null)
            return
        }

        val replied = AtomicBoolean(false)
        fun finishOnce(action: () -> Unit) {
            if (replied.compareAndSet(false, true)) {
                promptInFlight.set(false)
                action()
            }
        }

        val title = call.argument<String>("promptTitle")?.takeIf { it.isNotEmpty() } ?: "Unlock your vault"
        val subtitle = call.argument<String>("promptSubtitle")?.takeIf { it.isNotEmpty() }
            ?: "Use your face or fingerprint"
        val cancelLabel = call.argument<String>("cancelLabel")?.takeIf { it.isNotEmpty() } ?: "Use password"

        val executor = activity.mainExecutor
        val builder = BiometricPrompt.Builder(activity)
            .setTitle(title)
            .setSubtitle(subtitle)
            .setNegativeButton(cancelLabel, executor) { _, _ ->
                finishOnce { result.error("canceled", "canceled", null) }
            }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
        }

        builder.build().authenticate(
            BiometricPrompt.CryptoObject(cipher),
            CancellationSignal(),
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(authResult: BiometricPrompt.AuthenticationResult) {
                    val authedCipher = authResult.cryptoObject?.cipher
                    if (authedCipher == null) {
                        finishOnce { result.error("failed", "missing crypto object", null) }
                        return
                    }
                    var plaintext: ByteArray? = null
                    try {
                        authedCipher.updateAAD(VaultKeyFile.aad(accountKey, record.fingerprint))
                        plaintext = authedCipher.doFinal(record.ciphertext)
                        if (plaintext.size != VaultKeyFile.KEY_BYTES) {
                            finishOnce { result.error("failed", "unexpected key length", null) }
                            return
                        }
                        val keyBytes = plaintext
                        finishOnce {
                            result.success(
                                mapOf(
                                    "key" to keyBytes,
                                    "fingerprint" to record.fingerprint,
                                ),
                            )
                        }
                    } catch (_: Exception) {
                        finishOnce { result.error("failed", "could not open vault key", null) }
                    } finally {
                        plaintext?.let { Arrays.fill(it, 0) }
                    }
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    if (errorCode == BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS) {
                        wipeKeystoreAndFiles(dir)
                        finishOnce { result.error("invalidated", "biometrics removed", null) }
                        return
                    }
                    val code = mapAuthErrorCode(errorCode)
                    finishOnce { result.error(code, code, null) }
                }
            },
        )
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

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun initEncryptCipher(context: Context, dir: File): Cipher? {
        val existing = loadExistingKey()
        if (existing != null && isHardwareBacked(existing)) {
            try {
                return Cipher.getInstance(TRANSFORMATION).apply {
                    init(Cipher.ENCRYPT_MODE, existing)
                }
            } catch (_: KeyPermanentlyInvalidatedException) {
                wipeKeystoreAndFiles(dir)
            } catch (_: InvalidKeyException) {
                wipeKeystoreAndFiles(dir)
            }
        } else if (existing != null) {
            wipeKeystoreAndFiles(dir)
        }

        val fresh = generateHardwareKey(context) ?: return null
        return Cipher.getInstance(TRANSFORMATION).apply {
            init(Cipher.ENCRYPT_MODE, fresh)
        }
    }

    private fun loadExistingKey(): SecretKey? {
        return try {
            val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            keyStore.getKey(KEY_ALIAS, null) as? SecretKey
        } catch (_: Exception) {
            null
        }
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun generateHardwareKey(context: Context): SecretKey? {
        val hasStrongBox = context.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)
        val key = if (hasStrongBox) {
            try {
                generateKey(strongBox = true)
            } catch (_: StrongBoxUnavailableException) {
                generateKey(strongBox = false)
            }
        } else {
            generateKey(strongBox = false)
        }

        if (!isHardwareBacked(key)) {
            deleteKeystoreAlias()
            return null
        }
        return key
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun generateKey(strongBox: Boolean): SecretKey {
        val builder = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
            .setUnlockedDeviceRequired(true)
            .setIsStrongBoxBacked(strongBox)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        } else {
            @Suppress("DEPRECATION")
            builder.setUserAuthenticationValidityDurationSeconds(-1)
        }

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(builder.build())
        return generator.generateKey()
    }

    private fun isHardwareBacked(key: SecretKey): Boolean {
        return try {
            val factory = SecretKeyFactory.getInstance(key.algorithm, ANDROID_KEYSTORE)
            val info = factory.getKeySpec(key, KeyInfo::class.java) as KeyInfo
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                info.securityLevel == KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT ||
                    info.securityLevel == KeyProperties.SECURITY_LEVEL_STRONGBOX
            } else {
                @Suppress("DEPRECATION")
                info.isInsideSecureHardware
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun mapAuthErrorCode(errorCode: Int): String = when (errorCode) {
        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
        BiometricPrompt.BIOMETRIC_ERROR_CANCELED -> "canceled"
        BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS -> "unavailable"
        else -> "failed"
    }

    private fun keyDir(context: Context): File = File(context.noBackupFilesDir, KEY_DIR)

    private fun headDir(context: Context): File = File(context.noBackupFilesDir, HEAD_DIR)

    private fun loadOrCreateHeadKey(context: Context): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (keyStore.getKey(HEAD_KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val hasStrongBox = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)
        if (hasStrongBox) {
            try {
                return generateHeadKey(strongBox = true)
            } catch (_: Exception) {
                // Fall back to TEE/Keystore when StrongBox is unavailable.
            }
        }
        return generateHeadKey(strongBox = false)
    }

    private fun generateHeadKey(strongBox: Boolean): SecretKey {
        val builder = KeyGenParameterSpec.Builder(
            HEAD_KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(false)
        if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            builder.setIsStrongBoxBacked(true)
        }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(builder.build())
        return generator.generateKey()
    }

    private fun writeHeadPin(context: Context, accountKey: String, head: ByteArray) {
        val secretKey = loadOrCreateHeadKey(context)
        val cipher = Cipher.getInstance(TRANSFORMATION).apply {
            init(Cipher.ENCRYPT_MODE, secretKey)
            updateAAD(VaultIntegrityHeadFile.aad(accountKey))
        }
        val ciphertext = cipher.doFinal(head)
        VaultIntegrityHeadFile.write(headDir(context), accountKey, cipher.iv, ciphertext)
    }

    internal sealed class HeadPinReadOutcome {
        data object Absent : HeadPinReadOutcome()
        class Present(val bytes: ByteArray) : HeadPinReadOutcome()
        class Corrupt(val message: String) : HeadPinReadOutcome()
        class StorageError(val message: String) : HeadPinReadOutcome()
    }

    private fun readHeadPin(context: Context, accountKey: String?): HeadPinReadOutcome =
        readHeadPin(headDir(context), accountKey) {
            val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            keyStore.getKey(HEAD_KEY_ALIAS, null) as? SecretKey
        }

    internal fun readHeadPin(
        headDir: File,
        accountKey: String?,
        loadSecretKey: () -> SecretKey?,
    ): HeadPinReadOutcome {
        if (accountKey == null) {
            return HeadPinReadOutcome.Corrupt("invalid account key")
        }
        val file = VaultIntegrityHeadFile.fileFor(headDir, accountKey)
            ?: return HeadPinReadOutcome.Corrupt("invalid account key")
        val exists = try {
            file.exists()
        } catch (_: SecurityException) {
            return HeadPinReadOutcome.StorageError("could not inspect vault head pin")
        }
        if (!exists) {
            return HeadPinReadOutcome.Absent
        }
        if (!file.isFile) {
            return HeadPinReadOutcome.Corrupt("vault head pin path is not a file")
        }
        val rawBytes = try {
            file.readBytes()
        } catch (_: IOException) {
            return HeadPinReadOutcome.StorageError("could not read vault head pin")
        } catch (_: SecurityException) {
            return HeadPinReadOutcome.StorageError("could not read vault head pin")
        }
        if (rawBytes.size != VaultIntegrityHeadFile.FILE_BYTES ||
            rawBytes[0] != VaultIntegrityHeadFile.VERSION
        ) {
            return HeadPinReadOutcome.Corrupt("malformed vault head pin file")
        }
        val iv = rawBytes.copyOfRange(1, 1 + VaultIntegrityHeadFile.IV_BYTES)
        val ciphertext = rawBytes.copyOfRange(
            1 + VaultIntegrityHeadFile.IV_BYTES,
            VaultIntegrityHeadFile.FILE_BYTES,
        )
        val secretKey = try {
            loadSecretKey()
        } catch (_: Exception) {
            return HeadPinReadOutcome.StorageError("could not access Android Keystore")
        } ?: return HeadPinReadOutcome.Corrupt("vault head keystore key missing")

        return try {
            val cipher = Cipher.getInstance(TRANSFORMATION).apply {
                init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(GCM_TAG_BITS, iv))
                updateAAD(VaultIntegrityHeadFile.aad(accountKey))
            }
            val plaintext = cipher.doFinal(ciphertext)
            if (VaultIntegrityPin.decode(plaintext) == null) {
                HeadPinReadOutcome.Corrupt("malformed vault head pin payload")
            } else {
                HeadPinReadOutcome.Present(plaintext)
            }
        } catch (_: AEADBadTagException) {
            HeadPinReadOutcome.Corrupt("vault head pin authentication failed")
        } catch (_: InvalidKeyException) {
            HeadPinReadOutcome.Corrupt("vault head keystore key invalid")
        } catch (_: InvalidAlgorithmParameterException) {
            HeadPinReadOutcome.Corrupt("vault head pin parameters invalid")
        } catch (_: GeneralSecurityException) {
            HeadPinReadOutcome.StorageError("vault head pin decrypt failed")
        } catch (_: Exception) {
            HeadPinReadOutcome.StorageError("vault head pin read failed")
        }
    }

    private fun deleteKeystoreAlias() {
        try {
            val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
            if (keyStore.containsAlias(KEY_ALIAS)) {
                keyStore.deleteEntry(KEY_ALIAS)
            }
        } catch (_: Exception) {
            // Best effort.
        }
    }

    private fun wipeKeystoreAndFiles(dir: File) {
        VaultKeyFile.deleteAll(dir)
        dir.parentFile?.let { parent ->
            File(parent, AUTOFILL_CACHE_DIR).deleteRecursively()
        }
        deleteKeystoreAlias()
    }
}
