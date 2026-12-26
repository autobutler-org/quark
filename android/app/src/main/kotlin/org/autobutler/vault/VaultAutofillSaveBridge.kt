package org.autobutler.vault

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.autobutler.VaultKeyFile
import java.io.File
import java.util.Arrays

/**
 * Outcome of handing a newly submitted Android autofill login to Dart's vault
 * service (#3602).
 */
sealed class AutofillSaveOutcome {
    /** The new login was encrypted by Dart and uploaded via `POST /api/v1/vault/items`. */
    data class Saved(val itemId: Long) : AutofillSaveOutcome()

    /** The login was not saved; [message] is plain-language copy safe to show the user. */
    data class Error(val code: String, val message: String) : AutofillSaveOutcome()
}

/**
 * Lightweight vault readiness state queried from the running Flutter app before
 * prompting for biometrics or password (#3602).
 */
enum class AutofillAccountStatus {
    READY,
    SIGNED_OUT,
    NO_VAULT,
    UNKNOWN,
}

/**
 * Platform channel (`org.autobutler/vault_autofill_save`) bridging
 * [AutofillSaveActivity] into Dart's existing vault service and crypto path
 * (`AccountCrypto` + `VaultService.createItem` + `VaultAutofillCacheStore`,
 * #3602).
 *
 * Uses the same live-or-headless Flutter engine pattern as
 * `PhoneBackupBackground`:
 * - When Quark's own `FlutterEngine` is alive and ready, requests go straight
 *   to it with no extra startup cost.
 * - When Quark is closed, a short-lived headless `FlutterEngine` running
 *   `vaultAutofillSaveBackgroundMain` handles the save and is destroyed as
 *   soon as the request completes.
 *
 * Security invariants:
 * - Zero plaintext written to disk or passed through an `Intent`.
 * - Sensitive byte/char buffers (`loginPassword`, `accountPassword`,
 *   `vaultKey`) are wiped immediately after dispatch, cancellation, or error.
 * - Never logs secrets, passwords, usernames, URLs, or keys.
 * - Runs all engine and channel calls on Android's main looper.
 */
object VaultAutofillSaveBridge {
    const val CHANNEL = "org.autobutler/vault_autofill_save"
    const val ENTRYPOINT = "vaultAutofillSaveBackgroundMain"
    const val AUTH_MODE_BIOMETRIC = "biometric"
    const val AUTH_MODE_PASSWORD = "password"

    private const val SAVE_TIMEOUT_MS = 30_000L

    private class PendingRequest(
        val metadata: AutofillSaveMetadata,
        val loginPassword: CharArray,
        val authMode: String,
        val accountKey: String?,
        val vaultKey: ByteArray?,
        val accountPassword: CharArray?,
        val onResult: (AutofillSaveOutcome) -> Unit,
    ) {
        var sentTo: MethodChannel? = null
        var timeoutRunnable: Runnable? = null
        var completed = false

        fun wipeSecrets() {
            Arrays.fill(loginPassword, '\u0000')
            vaultKey?.let { VaultCrypto.wipe(it) }
            accountPassword?.let { Arrays.fill(it, '\u0000') }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var ready: MethodChannel? = null
    private var readyIsApp = false
    private var appChannel: MethodChannel? = null
    private var headless: FlutterEngine? = null
    private var headlessChannel: MethodChannel? = null

    private val active = mutableListOf<PendingRequest>()
    private val queued = mutableListOf<PendingRequest>()

    /** Whether the foreground/live Quark Flutter engine is currently attached and ready. */
    fun isAppReady(): Boolean = readyIsApp && ready != null

    /**
     * Attaches the save channel to [messenger]. [isApp] is `true` for
     * `MainActivity`'s engine and `false` for a headless save engine.
     */
    fun attach(
        messenger: BinaryMessenger,
        context: Context,
        isApp: Boolean,
    ): MethodChannel {
        val appContext = context.applicationContext
        val channel = (if (isApp) appChannel else null) ?: MethodChannel(messenger, CHANNEL)
        channel.setMethodCallHandler { call, result ->
            handle(call, result, channel, appContext, isApp)
        }
        if (isApp) appChannel = channel
        return channel
    }

    /** Detaches `MainActivity`'s engine when it is being destroyed. */
    fun detachApp() {
        val channel = appChannel ?: return
        appChannel = null
        if (ready === channel) {
            ready = null
            readyIsApp = false
        }
        val orphaned = active.filter { it.sentTo === channel }
        for (req in orphaned) {
            complete(
                req,
                AutofillSaveOutcome.Error(
                    code = "failed",
                    message = "Quark closed before the login could be saved. Try again.",
                ),
            )
        }
    }

    /**
     * Queries whether the signed-in account in the live Quark app is ready,
     * signed out, or has no vault. Does NOT start a headless engine when Quark
     * is closed — returns [AutofillAccountStatus.UNKNOWN] instead so tapping
     * "Not now" never incurs Flutter startup cost.
     */
    fun checkStatusIfAppReady(onResult: (AutofillAccountStatus) -> Unit) {
        runOnMain {
            val channel = if (readyIsApp) ready else null
            if (channel == null) {
                onResult(AutofillAccountStatus.UNKNOWN)
                return@runOnMain
            }
            channel.invokeMethod(
                "checkStatus",
                null,
                object : MethodChannel.Result {
                    override fun success(answer: Any?) {
                        val status = when (answer as? String) {
                            "ready" -> AutofillAccountStatus.READY
                            "signed_out" -> AutofillAccountStatus.SIGNED_OUT
                            "no_vault" -> AutofillAccountStatus.NO_VAULT
                            else -> AutofillAccountStatus.UNKNOWN
                        }
                        onResult(status)
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        onResult(AutofillAccountStatus.UNKNOWN)
                    }

                    override fun notImplemented() {
                        onResult(AutofillAccountStatus.UNKNOWN)
                    }
                },
            )
        }
    }

    /**
     * Hands a confirmed save request to Dart's vault service using either a
     * freshly unwrapped biometric [vaultKey] or a user-entered [accountPassword].
     *
     * Copies sensitive arrays immediately; callers should still wipe their own
     * buffers in `finally`.
     */
    fun submitSave(
        context: Context,
        metadata: AutofillSaveMetadata,
        loginPassword: CharArray,
        authMode: String,
        accountKey: String? = null,
        vaultKey: ByteArray? = null,
        accountPassword: CharArray? = null,
        onResult: (AutofillSaveOutcome) -> Unit,
    ) {
        val appContext = context.applicationContext
        val request = PendingRequest(
            metadata = metadata,
            loginPassword = loginPassword.copyOf(),
            authMode = authMode,
            accountKey = accountKey,
            vaultKey = vaultKey?.copyOf(),
            accountPassword = accountPassword?.copyOf(),
            onResult = onResult,
        )
        runOnMain {
            active.add(request)
            queued.add(request)
            val timeout = Runnable {
                complete(
                    request,
                    AutofillSaveOutcome.Error(
                        code = "failed",
                        message = "Quark took too long to save the login. Try again.",
                    ),
                )
            }
            request.timeoutRunnable = timeout
            mainHandler.postDelayed(timeout, SAVE_TIMEOUT_MS)

            if (ready == null && headless == null) {
                try {
                    startHeadless(appContext)
                } catch (_: Exception) {
                    complete(
                        request,
                        AutofillSaveOutcome.Error(
                            code = "failed",
                            message = "Couldn't open Quark to save the login. Try again.",
                        ),
                    )
                    return@runOnMain
                }
            }
            flush()
        }
    }

    private fun handle(
        call: MethodCall,
        result: MethodChannel.Result,
        channel: MethodChannel,
        appContext: Context,
        isApp: Boolean,
    ) {
        when (call.method) {
            "ready" -> {
                if (isApp) {
                    ready = channel
                    readyIsApp = true
                } else if (!readyIsApp) {
                    ready = channel
                }
                result.success(null)
                flush()
            }
            "autofillCacheDirectory" -> {
                val cacheDir = VaultAutofillReader.cacheDirectory(appContext)
                if (call.argument<Boolean>("create") == true && !cacheDir.exists()) {
                    cacheDir.mkdirs()
                }
                result.success(cacheDir.absolutePath)
            }
            "readKeystoreFingerprint" -> {
                val accountKey = call.argument<String>("accountKey")
                val fingerprint = if (accountKey != null && VaultCrypto.isValidAccountKey(accountKey)) {
                    VaultKeyFile.readFingerprint(VaultAutofillReader.keyDirectory(appContext), accountKey)
                } else {
                    null
                }
                result.success(fingerprint)
            }
            "deleteKeystoreKey" -> {
                val accountKey = call.argument<String>("accountKey")
                if (accountKey != null && VaultCrypto.isValidAccountKey(accountKey)) {
                    VaultKeyFile.delete(VaultAutofillReader.keyDirectory(appContext), accountKey)
                    val cacheDir = VaultAutofillReader.cacheDirectory(appContext)
                    File(cacheDir, "$accountKey.json").delete()
                    File(cacheDir, "$accountKey.json.tmp").delete()
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun flush() {
        val channel = ready ?: return
        val sending = queued.toList()
        queued.clear()
        for (req in sending) {
            if (req.completed) continue
            req.sentTo = channel
            val args = buildChannelArgs(req)
            // Wipe Kotlin-side secret copies immediately after building the
            // transient MethodChannel arguments map.
            req.wipeSecrets()
            channel.invokeMethod(
                "saveLogin",
                args,
                object : MethodChannel.Result {
                    override fun success(answer: Any?) {
                        complete(req, parseOutcome(answer))
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        complete(
                            req,
                            AutofillSaveOutcome.Error(
                                code = code.ifEmpty { "failed" },
                                message = message?.takeIf { it.isNotBlank() }
                                    ?: "Couldn't save the login.",
                            ),
                        )
                    }

                    override fun notImplemented() {
                        complete(
                            req,
                            AutofillSaveOutcome.Error(
                                code = "failed",
                                message = "Couldn't save the login.",
                            ),
                        )
                    }
                },
            )
        }
    }

    private fun buildChannelArgs(req: PendingRequest): Map<String, Any?> {
        val args = HashMap<String, Any?>(10)
        args["name"] = req.metadata.entryName
        args["url"] = req.metadata.url
        args["username"] = req.metadata.username
        args["password"] = String(req.loginPassword)
        args["authMode"] = req.authMode
        if (req.accountKey != null) {
            args["accountKey"] = req.accountKey
        }
        if (req.vaultKey != null) {
            args["vaultKey"] = req.vaultKey.copyOf()
        }
        if (req.accountPassword != null) {
            args["accountPassword"] = String(req.accountPassword)
        }
        val signerDigest = req.metadata.verifiedSignerDigest
        if (!req.metadata.isWebDomain && !signerDigest.isNullOrEmpty()) {
            val formatted = VaultAutofillAppMatcher.formatSha256Colon(signerDigest)
            if (formatted != null) {
                args["androidApp"] = mapOf(
                    "packageName" to req.metadata.requestingPackage,
                    "sha256CertFingerprints" to listOf(formatted),
                    "label" to req.metadata.appLabel,
                )
            }
        }
        return args
    }

    private fun parseOutcome(answer: Any?): AutofillSaveOutcome {
        val map = answer as? Map<*, *>
            ?: return AutofillSaveOutcome.Error("failed", "Couldn't save the login.")
        if (map["ok"] == true) {
            val itemId = (map["itemId"] as? Number)?.toLong() ?: 0L
            return AutofillSaveOutcome.Saved(itemId)
        }
        val code = (map["code"] as? String)?.takeIf { it.isNotBlank() } ?: "failed"
        val message = (map["message"] as? String)?.takeIf { it.isNotBlank() }
            ?: "Couldn't save the login."
        return AutofillSaveOutcome.Error(code = code, message = message)
    }

    private fun complete(request: PendingRequest, outcome: AutofillSaveOutcome) {
        if (request.completed) return
        request.completed = true
        request.timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        request.timeoutRunnable = null
        request.wipeSecrets()
        active.remove(request)
        queued.remove(request)
        try {
            request.onResult(outcome)
        } finally {
            maybeDestroyHeadless()
        }
    }

    private fun maybeDestroyHeadless() {
        val engine = headless ?: return
        if (active.isNotEmpty()) return
        if (!readyIsApp) ready = null
        headless = null
        headlessChannel = null
        engine.destroy()
    }

    private fun startHeadless(appContext: Context) {
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(appContext)
        loader.ensureInitializationComplete(appContext, null)
        val engine = FlutterEngine(appContext)
        val messenger = engine.dartExecutor.binaryMessenger
        headlessChannel = attach(messenger, appContext, isApp = false)
        headless = engine
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRYPOINT),
        )
    }

    private fun runOnMain(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            action()
        } else {
            mainHandler.post(action)
        }
    }
}
