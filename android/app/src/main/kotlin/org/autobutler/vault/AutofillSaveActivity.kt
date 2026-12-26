// cspell:ignore recents
package org.autobutler.vault

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.TextView
import android.widget.Toast
import androidx.annotation.RequiresApi
import org.autobutler.MainActivity
import org.autobutler.R
import org.autobutler.VaultKeyFile
import java.security.KeyStore
import java.util.Arrays
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Ephemeral, non-exported save confirmation and unlock dialog launched by
 * [QuarkAutofillService.onSaveRequest] (#3602).
 *
 * Security invariants:
 * - Receives only an opaque random `saveId` in its `Intent`; passwords and
 *   usernames never cross an `Intent` boundary or touch disk.
 * - Protected by `WindowManager.LayoutParams.FLAG_SECURE` and excluded from
 *   recents.
 * - Asks in plain words ("Save this login to Quark?") showing only the site or
 *   app name and username — never the password.
 * - Requires either per-use `BIOMETRIC_STRONG` `CryptoObject`-bound unlock via
 *   `BiometricPrompt` or Quark password unlock verified by Dart's existing
 *   `AccountCrypto` path before anything is encrypted or uploaded.
 * - Hands the confirmed save to Dart's vault service via
 *   [VaultAutofillSaveBridge] so encryption, `POST /api/v1/vault/items`, and
 *   shared cache updates stay in one place with zero API changes.
 * - Immediately wipes pending passwords on save, cancel, terminal error, or
 *   activity destroy, and never logs credentials.
 */
class AutofillSaveActivity : Activity() {
    private var saveId: String? = null
    private var metadata: AutofillSaveMetadata? = null
    private var readyAccount: AutofillAccountCandidate? = null
    private var cancellationSignal: CancellationSignal? = null
    private var inPasswordMode = false
    private val savingInFlight = AtomicBoolean(false)

    private lateinit var summaryView: TextView
    private lateinit var messageView: TextView
    private lateinit var passwordInput: EditText
    private lateinit var primaryButton: Button
    private lateinit var secondaryButton: Button
    private lateinit var cancelButton: Button

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            finish()
            return
        }

        val pendingId = intent?.getStringExtra(EXTRA_SAVE_ID)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        val pendingMeta = VaultAutofillSaveStore.peekMetadata(pendingId)
        if (pendingId == null || pendingMeta == null) {
            finish()
            return
        }

        // Defense-in-depth: re-verify native app single-signer digest.
        if (!pendingMeta.isWebDomain) {
            val currentDigest = VaultAutofillBrowsers.installedSingleSignerDigest(
                this,
                pendingMeta.requestingPackage,
            )
            val expectedDigest = pendingMeta.verifiedSignerDigest
            if (currentDigest == null ||
                expectedDigest == null ||
                !VaultAutofillAppMatcher.matchesFingerprintList(
                    listOf(expectedDigest),
                    currentDigest,
                )
            ) {
                VaultAutofillSaveStore.discard(pendingId)
                finish()
                return
            }
        }

        saveId = pendingId
        metadata = pendingMeta

        setContentView(R.layout.autofill_save_activity)
        summaryView = findViewById(R.id.autofill_save_summary)
        messageView = findViewById(R.id.autofill_save_message)
        passwordInput = findViewById(R.id.autofill_save_password)
        primaryButton = findViewById(R.id.autofill_save_primary)
        secondaryButton = findViewById(R.id.autofill_save_secondary)
        cancelButton = findViewById(R.id.autofill_save_cancel)

        summaryView.text = formatSummary(pendingMeta)
        cancelButton.setOnClickListener { discardAndFinish() }

        // Check if biometrics are ready for any cached account (including an
        // empty vault, since saving the first login is a common case).
        val accounts = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            VaultAutofillMatcher.hasStrongBiometrics(this)
        ) {
            VaultAutofillMatcher.findReadyAccounts(this)
        } else {
            emptyList()
        }
        readyAccount = accounts.firstOrNull()

        if (readyAccount != null) {
            showBiometricConfirmState()
        } else if (hasInvalidatedKeystoreKey()) {
            wipeInvalidatedKeystore()
            showPasswordMode(getString(R.string.autofill_save_biometric_changed_message))
        } else {
            showPasswordMode(getString(R.string.autofill_save_locked_message))
        }

        // If the live Quark app is already open and signed out (or has no
        // vault), show the clear message immediately without waiting for input.
        VaultAutofillSaveBridge.checkStatusIfAppReady { status ->
            if (isFinishing || isDestroyed || savingInFlight.get()) return@checkStatusIfAppReady
            when (status) {
                AutofillAccountStatus.SIGNED_OUT -> {
                    showOpenQuarkState(getString(R.string.autofill_save_signed_out_message))
                }
                AutofillAccountStatus.NO_VAULT -> {
                    showOpenQuarkState(getString(R.string.autofill_save_no_vault_message))
                }
                AutofillAccountStatus.READY,
                AutofillAccountStatus.UNKNOWN,
                -> Unit
            }
        }
    }

    override fun onDestroy() {
        cancellationSignal?.cancel()
        cancellationSignal = null
        clearPasswordField()
        VaultAutofillSaveStore.discard(saveId)
        super.onDestroy()
    }

    private fun formatSummary(meta: AutofillSaveMetadata): String {
        val cleanUsername = meta.username.trim()
        return if (meta.isWebDomain) {
            if (cleanUsername.isNotEmpty()) {
                getString(
                    R.string.autofill_save_summary_web_with_user,
                    meta.entryName,
                    meta.appLabel,
                    cleanUsername,
                )
            } else {
                getString(
                    R.string.autofill_save_summary_web,
                    meta.entryName,
                    meta.appLabel,
                )
            }
        } else {
            if (cleanUsername.isNotEmpty()) {
                getString(
                    R.string.autofill_save_summary_app_with_user,
                    meta.entryName,
                    cleanUsername,
                )
            } else {
                meta.entryName
            }
        }
    }

    private fun showBiometricConfirmState() {
        inPasswordMode = false
        clearPasswordField()
        passwordInput.visibility = View.GONE
        messageView.text = getString(R.string.autofill_save_biometric_message)
        messageView.visibility = View.VISIBLE

        primaryButton.text = getString(R.string.autofill_save_action)
        primaryButton.isEnabled = true
        primaryButton.visibility = View.VISIBLE
        primaryButton.setOnClickListener { startBiometricSave() }

        secondaryButton.text = getString(R.string.autofill_save_use_password_action)
        secondaryButton.isEnabled = true
        secondaryButton.visibility = View.VISIBLE
        secondaryButton.setOnClickListener {
            showPasswordMode(getString(R.string.autofill_save_password_prompt_message))
        }

        cancelButton.text = getString(R.string.autofill_save_not_now_action)
        cancelButton.isEnabled = true
    }

    private fun showPasswordMode(message: String) {
        inPasswordMode = true
        messageView.text = message
        messageView.visibility = View.VISIBLE
        passwordInput.visibility = View.VISIBLE
        passwordInput.isEnabled = true

        primaryButton.text = getString(R.string.autofill_save_unlock_action)
        primaryButton.isEnabled = true
        primaryButton.visibility = View.VISIBLE
        primaryButton.setOnClickListener { submitPasswordSave() }

        secondaryButton.visibility = View.GONE
        cancelButton.text = getString(R.string.autofill_save_not_now_action)
        cancelButton.isEnabled = true
    }

    private fun showSavingState() {
        messageView.text = getString(R.string.autofill_save_saving_message)
        messageView.visibility = View.VISIBLE
        passwordInput.isEnabled = false
        primaryButton.isEnabled = false
        secondaryButton.isEnabled = false
        cancelButton.isEnabled = false
    }

    private fun showOpenQuarkState(message: String) {
        VaultAutofillSaveStore.discard(saveId)
        clearPasswordField()
        passwordInput.visibility = View.GONE
        secondaryButton.visibility = View.GONE

        messageView.text = message
        messageView.visibility = View.VISIBLE

        primaryButton.text = getString(R.string.autofill_open_quark_action)
        primaryButton.isEnabled = true
        primaryButton.visibility = View.VISIBLE
        primaryButton.setOnClickListener { launchQuarkAndFinish() }

        cancelButton.text = getString(R.string.autofill_save_close_action)
        cancelButton.isEnabled = true
        cancelButton.setOnClickListener { discardAndFinish() }
    }

    private fun showExpiredState() {
        VaultAutofillSaveStore.discard(saveId)
        clearPasswordField()
        passwordInput.visibility = View.GONE
        secondaryButton.visibility = View.GONE
        primaryButton.visibility = View.GONE

        messageView.text = getString(R.string.autofill_save_expired_message)
        messageView.visibility = View.VISIBLE

        cancelButton.text = getString(R.string.autofill_save_close_action)
        cancelButton.isEnabled = true
        cancelButton.setOnClickListener { discardAndFinish() }
    }

    private fun startBiometricSave() {
        val account = readyAccount
        val meta = metadata
        if (account == null || meta == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            showPasswordMode(getString(R.string.autofill_save_locked_message))
            return
        }
        if (VaultAutofillSaveStore.peekMetadata(saveId) == null) {
            showExpiredState()
            return
        }
        if (!savingInFlight.compareAndSet(false, true)) return

        val prepared = VaultAutofillReader.prepareKeyDecrypt(this, account.accountKey)
        when (prepared) {
            is VaultKeyPrepareResult.Invalidated -> {
                savingInFlight.set(false)
                readyAccount = null
                wipeInvalidatedKeystore()
                showPasswordMode(getString(R.string.autofill_save_biometric_changed_message))
            }
            is VaultKeyPrepareResult.Unavailable,
            is VaultKeyPrepareResult.Failed,
            -> {
                savingInFlight.set(false)
                readyAccount = null
                showPasswordMode(getString(R.string.autofill_save_locked_message))
            }
            is VaultKeyPrepareResult.Ready -> {
                launchBiometricPrompt(prepared, account, meta)
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun launchBiometricPrompt(
        prepared: VaultKeyPrepareResult.Ready,
        account: AutofillAccountCandidate,
        meta: AutofillSaveMetadata,
    ) {
        val signal = CancellationSignal()
        cancellationSignal = signal
        val executor = mainExecutor

        val builder = BiometricPrompt.Builder(this)
            .setTitle(getString(R.string.autofill_save_dialog_title))
            .setSubtitle(meta.entryName)
            .setNegativeButton(
                getString(R.string.autofill_save_use_password_action),
                executor,
            ) { _, _ ->
                savingInFlight.set(false)
                if (!isFinishing && !isDestroyed) {
                    showPasswordMode(getString(R.string.autofill_save_password_prompt_message))
                }
            }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
        }

        builder.build().authenticate(
            BiometricPrompt.CryptoObject(prepared.cipher),
            signal,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(
                    result: BiometricPrompt.AuthenticationResult,
                ) {
                    val authedCipher = result.cryptoObject?.cipher
                    if (authedCipher == null) {
                        savingInFlight.set(false)
                        showPasswordMode(getString(R.string.autofill_save_biometric_failed_message))
                        return
                    }
                    val vaultKey = VaultAutofillReader.unwrapVaultKey(
                        accountKey = prepared.accountKey,
                        record = prepared.record,
                        authenticatedCipher = authedCipher,
                    )
                    if (vaultKey == null) {
                        savingInFlight.set(false)
                        showPasswordMode(getString(R.string.autofill_save_biometric_failed_message))
                        return
                    }
                    val loginPassword = VaultAutofillSaveStore.copyPassword(saveId)
                    if (loginPassword == null) {
                        VaultCrypto.wipe(vaultKey)
                        savingInFlight.set(false)
                        showExpiredState()
                        return
                    }
                    showSavingState()
                    try {
                        VaultAutofillSaveBridge.submitSave(
                            context = this@AutofillSaveActivity,
                            metadata = meta,
                            loginPassword = loginPassword,
                            authMode = VaultAutofillSaveBridge.AUTH_MODE_BIOMETRIC,
                            accountKey = account.accountKey,
                            vaultKey = vaultKey,
                        ) { outcome ->
                            handleBridgeOutcome(outcome)
                        }
                    } finally {
                        VaultCrypto.wipe(vaultKey)
                        Arrays.fill(loginPassword, '\u0000')
                    }
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    savingInFlight.set(false)
                    if (isFinishing || isDestroyed) return
                    when (errorCode) {
                        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
                        BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
                        -> {
                            // Canceling is not an error; keep the confirmation dialog up
                            // so the user can tap Not now or retry.
                            showBiometricConfirmState()
                        }
                        BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS -> {
                            readyAccount = null
                            wipeInvalidatedKeystore()
                            showPasswordMode(
                                getString(R.string.autofill_save_biometric_changed_message),
                            )
                        }
                        else -> {
                            showPasswordMode(
                                getString(R.string.autofill_save_biometric_failed_message),
                            )
                        }
                    }
                }
            },
        )
    }

    private fun submitPasswordSave() {
        val meta = metadata ?: return
        val editable = passwordInput.text
        if (editable == null || editable.isEmpty()) {
            messageView.text = getString(R.string.autofill_save_password_required_message)
            messageView.visibility = View.VISIBLE
            return
        }
        val len = editable.length
        val accountPassword = CharArray(len)
        editable.getChars(0, len, accountPassword, 0)
        clearPasswordField()

        val loginPassword = VaultAutofillSaveStore.copyPassword(saveId)
        if (loginPassword == null) {
            Arrays.fill(accountPassword, '\u0000')
            showExpiredState()
            return
        }
        if (!savingInFlight.compareAndSet(false, true)) {
            Arrays.fill(accountPassword, '\u0000')
            Arrays.fill(loginPassword, '\u0000')
            return
        }

        showSavingState()
        try {
            VaultAutofillSaveBridge.submitSave(
                context = this,
                metadata = meta,
                loginPassword = loginPassword,
                authMode = VaultAutofillSaveBridge.AUTH_MODE_PASSWORD,
                accountPassword = accountPassword,
            ) { outcome ->
                handleBridgeOutcome(outcome)
            }
        } finally {
            Arrays.fill(accountPassword, '\u0000')
            Arrays.fill(loginPassword, '\u0000')
        }
    }

    private fun handleBridgeOutcome(outcome: AutofillSaveOutcome) {
        savingInFlight.set(false)
        if (isFinishing || isDestroyed) return
        when (outcome) {
            is AutofillSaveOutcome.Saved -> {
                VaultAutofillSaveStore.discard(saveId)
                Toast.makeText(
                    applicationContext,
                    R.string.autofill_save_success_toast,
                    Toast.LENGTH_SHORT,
                ).show()
                finish()
            }
            is AutofillSaveOutcome.Error -> {
                when (outcome.code) {
                    "signed_out",
                    "no_vault",
                    "restored_vault",
                    -> showOpenQuarkState(outcome.message)
                    "biometric_stale" -> {
                        readyAccount = null
                        showPasswordMode(outcome.message)
                    }
                    "wrong_password" -> showPasswordMode(outcome.message)
                    else -> {
                        if (VaultAutofillSaveStore.peekMetadata(saveId) == null) {
                            showExpiredState()
                        } else if (inPasswordMode || readyAccount == null) {
                            showPasswordMode(outcome.message)
                        } else {
                            showBiometricConfirmState()
                            messageView.text = outcome.message
                            messageView.visibility = View.VISIBLE
                        }
                    }
                }
            }
        }
    }

    private fun hasInvalidatedKeystoreKey(): Boolean {
        val keyDir = VaultAutofillReader.keyDirectory(this)
        val files = keyDir.listFiles() ?: return false
        for (file in files) {
            if (!file.isFile || !file.name.endsWith(".bin")) continue
            val accountKey = file.name.removeSuffix(".bin")
            if (!VaultCrypto.isValidAccountKey(accountKey)) continue
            if (VaultAutofillReader.prepareKeyDecrypt(this, accountKey)
                is VaultKeyPrepareResult.Invalidated
            ) {
                return true
            }
        }
        return false
    }

    private fun wipeInvalidatedKeystore() {
        VaultKeyFile.deleteAll(VaultAutofillReader.keyDirectory(this))
        VaultAutofillReader.cacheDirectory(this).deleteRecursively()
        try {
            val keyStore = KeyStore.getInstance(VaultAutofillReader.ANDROID_KEYSTORE)
                .apply { load(null) }
            if (keyStore.containsAlias(VaultAutofillReader.KEY_ALIAS)) {
                keyStore.deleteEntry(VaultAutofillReader.KEY_ALIAS)
            }
        } catch (_: Exception) {
            // Best effort.
        }
    }

    private fun clearPasswordField() {
        if (::passwordInput.isInitialized) {
            passwordInput.text?.clear()
        }
    }

    private fun launchQuarkAndFinish() {
        VaultAutofillSaveStore.discard(saveId)
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        try {
            startActivity(launchIntent)
        } catch (_: Exception) {
            // Best effort.
        }
        finish()
    }

    private fun discardAndFinish() {
        VaultAutofillSaveStore.discard(saveId)
        clearPasswordField()
        finish()
    }

    companion object {
        private const val EXTRA_SAVE_ID = "org.autobutler.vault.autofill.SAVE_ID"

        /** Creates an explicit intent carrying only the opaque [saveId] token. */
        fun createSaveIntent(context: Context, saveId: String): Intent =
            Intent(context, AutofillSaveActivity::class.java).apply {
                putExtra(EXTRA_SAVE_ID, saveId)
            }
    }
}
