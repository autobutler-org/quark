// cspell:ignore recents Parcelable
package org.autobutler.vault

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.text.format.DateFormat
import android.view.LayoutInflater
import android.view.View
import android.view.WindowManager
import android.view.autofill.AutofillId
import android.view.autofill.AutofillManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.annotation.RequiresApi
import org.autobutler.MainActivity
import org.autobutler.R
import org.autobutler.VaultKeyFile
import java.security.KeyStore
import java.util.Date
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Ephemeral, non-exported authentication and credential-picker activity
 * launched by [QuarkAutofillService]'s immutable `PendingIntent` (#3600).
 *
 * Responsibilities:
 * - Shows anti-phishing context naming both the requesting app's label and the
 *   verified domain before prompting for biometrics (#3706).
 * - Requires a per-use `BIOMETRIC_STRONG` `CryptoObject`-bound `BiometricPrompt`
 *   using the `AndroidKeyStore` key from #5291 before unwrapping the vault key
 *   or decrypting any items via [VaultAutofillReader] (#3597).
 * - Never writes, logs, or retains decrypted credentials beyond the single
 *   `AutofillManager.EXTRA_AUTHENTICATION_RESULT` response.
 * - Never includes passwords in dataset presentations or picker rows.
 */
class AutofillUnlockActivity : Activity() {
    private var cancellationSignal: CancellationSignal? = null
    private var pendingMatches: List<VaultOpenedItem> = emptyList()
    private val promptLaunched = AtomicBoolean(false)

    private lateinit var contextView: TextView
    private lateinit var messageView: TextView
    private lateinit var listScrollView: ScrollView
    private lateinit var listContainer: LinearLayout
    private lateinit var footerView: TextView
    private lateinit var openQuarkButton: Button
    private lateinit var cancelButton: Button

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Prevent screenshots and recents thumbnails of unlock and picker UI.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            finishCanceled()
            return
        }

        if (intent?.getBooleanExtra(EXTRA_OPEN_QUARK_ONLY, false) == true) {
            launchQuarkAndCancel()
            return
        }

        val usernameId = readAutofillId(EXTRA_USERNAME_ID)
        val passwordId = readAutofillId(EXTRA_PASSWORD_ID)
        val requestingPackage = intent?.getStringExtra(EXTRA_REQUESTING_PACKAGE)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }

        if ((usernameId == null && passwordId == null) || requestingPackage == null) {
            finishCanceled()
            return
        }

        val rawWebDomain = intent?.getStringExtra(EXTRA_WEB_DOMAIN)
        val rawWebScheme = intent?.getStringExtra(EXTRA_WEB_SCHEME) ?: "https"
        // Re-verify browser trust inside the activity as defense-in-depth.
        val trustedBrowser = VaultAutofillBrowsers.isTrustedBrowser(this, requestingPackage)
        val target = VaultAutofillMatcher.resolveTarget(
            requestingPackage = requestingPackage,
            rawWebDomain = rawWebDomain,
            rawWebScheme = rawWebScheme,
            isTrustedBrowser = trustedBrowser,
        )
        val appLabel = VaultAutofillBrowsers.resolveAppLabel(this, requestingPackage)

        setContentView(R.layout.autofill_unlock_activity)
        contextView = findViewById(R.id.autofill_unlock_context)
        messageView = findViewById(R.id.autofill_unlock_message)
        listScrollView = findViewById(R.id.autofill_unlock_list_scroll)
        listContainer = findViewById(R.id.autofill_unlock_list)
        footerView = findViewById(R.id.autofill_unlock_footer)
        openQuarkButton = findViewById(R.id.autofill_unlock_open_quark)
        cancelButton = findViewById(R.id.autofill_unlock_cancel)

        val phishingContext = when (target) {
            is AutofillTarget.WebDomain -> getString(
                R.string.autofill_context_web,
                target.displayTarget,
                appLabel,
            )
            is AutofillTarget.NativeApp -> getString(R.string.autofill_context_app, appLabel)
        }
        contextView.text = phishingContext

        cancelButton.setOnClickListener { finishCanceled() }
        openQuarkButton.setOnClickListener { launchQuarkAndCancel() }

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            !VaultAutofillMatcher.hasStrongBiometrics(this)
        ) {
            showOpenQuarkState(getString(R.string.autofill_locked_message))
            return
        }

        val readyAccounts = VaultAutofillMatcher.findReadyAccounts(this)
        if (readyAccounts.isEmpty()) {
            showOpenQuarkState(getString(R.string.autofill_locked_message))
            return
        }

        val account = readyAccounts.first()
        maybeShowStaleFooter(account.snapshot)

        val prepared = VaultAutofillReader.prepareKeyDecrypt(this, account.accountKey)
        when (prepared) {
            is VaultKeyPrepareResult.Invalidated -> {
                wipeInvalidatedKeystore()
                showOpenQuarkState(getString(R.string.autofill_biometric_changed_message))
            }
            is VaultKeyPrepareResult.Unavailable,
            is VaultKeyPrepareResult.Failed,
            -> {
                showOpenQuarkState(getString(R.string.autofill_locked_message))
            }
            is VaultKeyPrepareResult.Ready -> {
                // Post after layout so the anti-phishing context is visible and
                // the window has focus before BiometricPrompt opens.
                window.decorView.post {
                    if (!isFinishing && !isDestroyed && promptLaunched.compareAndSet(false, true)) {
                        startBiometricPrompt(
                            prepared = prepared,
                            account = account,
                            target = target,
                            phishingContext = phishingContext,
                            usernameId = usernameId,
                            passwordId = passwordId,
                        )
                    }
                }
            }
        }
    }

    override fun onDestroy() {
        cancellationSignal?.cancel()
        cancellationSignal = null
        clearPendingMatches()
        super.onDestroy()
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun startBiometricPrompt(
        prepared: VaultKeyPrepareResult.Ready,
        account: AutofillAccountCandidate,
        target: AutofillTarget,
        phishingContext: String,
        usernameId: AutofillId?,
        passwordId: AutofillId?,
    ) {
        val signal = CancellationSignal()
        cancellationSignal = signal
        val executor = mainExecutor

        val builder = BiometricPrompt.Builder(this)
            .setTitle(getString(R.string.autofill_prompt_title))
            .setSubtitle(phishingContext)
            .setNegativeButton(getString(R.string.autofill_prompt_cancel), executor) { _, _ ->
                finishCanceled()
            }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
        }

        builder.build().authenticate(
            BiometricPrompt.CryptoObject(prepared.cipher),
            signal,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    val authedCipher = result.cryptoObject?.cipher
                    if (authedCipher == null) {
                        showOpenQuarkState(getString(R.string.autofill_locked_message))
                        return
                    }
                    handleUnlocked(
                        account = account,
                        prepared = prepared,
                        authenticatedCipher = authedCipher,
                        target = target,
                        usernameId = usernameId,
                        passwordId = passwordId,
                    )
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    when (errorCode) {
                        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
                        BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
                        -> finishCanceled()
                        BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS -> {
                            wipeInvalidatedKeystore()
                            showOpenQuarkState(
                                getString(R.string.autofill_biometric_changed_message),
                            )
                        }
                        else -> showOpenQuarkState(getString(R.string.autofill_locked_message))
                    }
                }
            },
        )
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun handleUnlocked(
        account: AutofillAccountCandidate,
        prepared: VaultKeyPrepareResult.Ready,
        authenticatedCipher: javax.crypto.Cipher,
        target: AutofillTarget,
        usernameId: AutofillId?,
        passwordId: AutofillId?,
    ) {
        val vaultKey = VaultAutofillReader.unwrapVaultKey(
            accountKey = prepared.accountKey,
            record = prepared.record,
            authenticatedCipher = authenticatedCipher,
        )
        if (vaultKey == null) {
            showOpenQuarkState(getString(R.string.autofill_locked_message))
            return
        }

        val readResult = try {
            VaultAutofillReader.openSnapshot(account.snapshot, vaultKey)
        } finally {
            VaultCrypto.wipe(vaultKey)
        }

        if (readResult !is VaultReadResult.Success) {
            showOpenQuarkState(getString(R.string.autofill_locked_message))
            return
        }

        val matches = VaultAutofillMatcher.match(target, readResult.items)
        when {
            matches.isEmpty() -> {
                showOpenQuarkState(
                    getString(R.string.autofill_no_match_message, target.displayTarget),
                )
            }
            matches.size == 1 -> {
                returnFilledDataset(matches[0].data, usernameId, passwordId)
            }
            else -> {
                showMatchPicker(matches, usernameId, passwordId)
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun showMatchPicker(
        matches: List<VaultOpenedItem>,
        usernameId: AutofillId?,
        passwordId: AutofillId?,
    ) {
        pendingMatches = matches
        messageView.text = getString(R.string.autofill_choose_login_message)
        messageView.visibility = View.VISIBLE
        openQuarkButton.visibility = View.GONE
        listContainer.removeAllViews()

        val inflater = LayoutInflater.from(this)
        for ((index, match) in matches.withIndex()) {
            val row = inflater.inflate(R.layout.autofill_dataset_item, listContainer, false)
            val titleView = row.findViewById<TextView>(R.id.autofill_item_title)
            val subtitleView = row.findViewById<TextView>(R.id.autofill_item_subtitle)
            // Picker rows show only entry name and username — never password.
            titleView.text = match.data.name.trim().ifEmpty {
                getString(R.string.autofill_saved_login_fallback)
            }
            val username = match.data.username.trim()
            if (username.isEmpty()) {
                subtitleView.visibility = View.GONE
            } else {
                subtitleView.visibility = View.VISIBLE
                subtitleView.text = username
            }
            row.isClickable = true
            row.isFocusable = true
            row.setOnClickListener {
                val chosen = pendingMatches.getOrNull(index)?.data
                if (chosen != null) {
                    returnFilledDataset(chosen, usernameId, passwordId)
                } else {
                    finishCanceled()
                }
            }
            listContainer.addView(row)
        }
        listScrollView.visibility = View.VISIBLE
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun returnFilledDataset(
        entry: VaultItemData,
        usernameId: AutofillId?,
        passwordId: AutofillId?,
    ) {
        val dataset = VaultAutofillDatasets.buildFilledDataset(
            context = this,
            entry = entry,
            usernameId = usernameId,
            passwordId = passwordId,
        )
        clearPendingMatches()
        if (dataset == null) {
            finishCanceled()
            return
        }
        val reply = Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, dataset)
        setResult(RESULT_OK, reply)
        finish()
    }

    private fun showOpenQuarkState(message: String) {
        clearPendingMatches()
        listScrollView.visibility = View.GONE
        messageView.text = message
        messageView.visibility = View.VISIBLE
        openQuarkButton.visibility = View.VISIBLE
    }

    private fun maybeShowStaleFooter(snapshot: VaultAutofillSnapshot) {
        if (!snapshot.isStaleAt(System.currentTimeMillis())) return
        val formatted = DateFormat.getMediumDateFormat(this)
            .format(Date(snapshot.syncedAtEpochMillis))
        footerView.text = getString(R.string.autofill_stale_footer, formatted)
        footerView.visibility = View.VISIBLE
    }

    private fun launchQuarkAndCancel() {
        clearPendingMatches()
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        try {
            startActivity(launchIntent)
        } catch (_: Exception) {
            // Best-effort launch; always fill nothing.
        }
        finishCanceled()
    }

    private fun finishCanceled() {
        clearPendingMatches()
        setResult(RESULT_CANCELED)
        finish()
    }

    private fun clearPendingMatches() {
        pendingMatches = emptyList()
        if (::listContainer.isInitialized) {
            listContainer.removeAllViews()
        }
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

    @RequiresApi(Build.VERSION_CODES.O)
    private fun readAutofillId(key: String): AutofillId? {
        val currentIntent = intent ?: return null
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            currentIntent.getParcelableExtra(key, AutofillId::class.java)
        } else {
            @Suppress("DEPRECATION")
            currentIntent.getParcelableExtra<AutofillId>(key)
        }
    }

    companion object {
        private const val EXTRA_OPEN_QUARK_ONLY = "org.autobutler.vault.autofill.OPEN_QUARK_ONLY"
        private const val EXTRA_USERNAME_ID = "org.autobutler.vault.autofill.USERNAME_ID"
        private const val EXTRA_PASSWORD_ID = "org.autobutler.vault.autofill.PASSWORD_ID"
        private const val EXTRA_REQUESTING_PACKAGE = "org.autobutler.vault.autofill.REQUESTING_PACKAGE"
        private const val EXTRA_WEB_DOMAIN = "org.autobutler.vault.autofill.WEB_DOMAIN"
        private const val EXTRA_WEB_SCHEME = "org.autobutler.vault.autofill.WEB_SCHEME"

        /** Creates an explicit intent that launches Quark and fills nothing. */
        fun createOpenQuarkIntent(context: Context): Intent =
            Intent(context, AutofillUnlockActivity::class.java).apply {
                putExtra(EXTRA_OPEN_QUARK_ONLY, true)
            }

        /** Creates an explicit intent for biometric unlock and fill. */
        @RequiresApi(Build.VERSION_CODES.O)
        fun createUnlockIntent(
            context: Context,
            usernameId: AutofillId?,
            passwordId: AutofillId?,
            requestingPackage: String,
            webDomain: String?,
            webScheme: String,
        ): Intent = Intent(context, AutofillUnlockActivity::class.java).apply {
            if (usernameId != null) putExtra(EXTRA_USERNAME_ID, usernameId)
            if (passwordId != null) putExtra(EXTRA_PASSWORD_ID, passwordId)
            putExtra(EXTRA_REQUESTING_PACKAGE, requestingPackage)
            if (webDomain != null) putExtra(EXTRA_WEB_DOMAIN, webDomain)
            putExtra(EXTRA_WEB_SCHEME, webScheme)
        }
    }
}
