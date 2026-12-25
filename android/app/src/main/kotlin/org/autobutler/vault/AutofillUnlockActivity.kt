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
import android.text.Editable
import android.text.TextWatcher
import android.text.format.DateFormat
import android.view.LayoutInflater
import android.view.View
import android.view.WindowManager
import android.view.autofill.AutofillId
import android.view.autofill.AutofillManager
import android.widget.Button
import android.widget.EditText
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
 * launched by [QuarkAutofillService]'s immutable `PendingIntent` (#3600, #3601).
 *
 * Responsibilities:
 * - Shows anti-phishing context naming both the requesting app's label and the
 *   verified domain (or native app label) before prompting for biometrics (#3706).
 * - Re-verifies browser trust and, for native apps, the requesting app's
 *   single-signer APK certificate SHA-256 digest via `PackageManager` before
 *   offering or linking any entry (never matches on package name alone, #3601).
 * - Requires a per-use `BIOMETRIC_STRONG` `CryptoObject`-bound `BiometricPrompt`
 *   using the `AndroidKeyStore` key from #5291 before unwrapping the vault key
 *   or decrypting any items via [VaultAutofillReader] (#3597).
 * - Verifies candidate Digital Asset Links domains directly over HTTPS when a
 *   native app has no stored link yet, and offers a plain-words first-time
 *   linking prompt ("Use this login for Example Bank?") when no entry matches.
 * - Never writes, logs, or retains decrypted credentials beyond the single
 *   `AutofillManager.EXTRA_AUTHENTICATION_RESULT` response.
 * - Never includes passwords in dataset presentations, picker rows, or
 *   confirmation text.
 */
class AutofillUnlockActivity : Activity() {
    private var cancellationSignal: CancellationSignal? = null
    private var dalVerificationThread: Thread? = null
    private var pendingMatches: List<VaultOpenedItem> = emptyList()
    private var fillableEntries: List<VaultOpenedItem> = emptyList()
    private var searchWatcher: TextWatcher? = null
    private val promptLaunched = AtomicBoolean(false)

    private lateinit var contextView: TextView
    private lateinit var messageView: TextView
    private lateinit var searchInput: EditText
    private lateinit var confirmDetailView: TextView
    private lateinit var listScrollView: ScrollView
    private lateinit var listContainer: LinearLayout
    private lateinit var linkActionsContainer: LinearLayout
    private lateinit var linkRememberButton: Button
    private lateinit var linkOnceButton: Button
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

        // Re-verify the requesting native app's single signing certificate
        // inside the activity before offering biometrics or matching (#3601).
        val verifiedSignerDigest = if (target is AutofillTarget.NativeApp) {
            VaultAutofillBrowsers.installedSingleSignerDigest(this, target.packageName)
        } else {
            null
        }

        setContentView(R.layout.autofill_unlock_activity)
        contextView = findViewById(R.id.autofill_unlock_context)
        messageView = findViewById(R.id.autofill_unlock_message)
        searchInput = findViewById(R.id.autofill_unlock_search)
        confirmDetailView = findViewById(R.id.autofill_unlock_confirm_detail)
        listScrollView = findViewById(R.id.autofill_unlock_list_scroll)
        listContainer = findViewById(R.id.autofill_unlock_list)
        linkActionsContainer = findViewById(R.id.autofill_unlock_link_actions)
        linkRememberButton = findViewById(R.id.autofill_unlock_link_remember)
        linkOnceButton = findViewById(R.id.autofill_unlock_link_once)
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

        if (target is AutofillTarget.NativeApp && verifiedSignerDigest == null) {
            showOpenQuarkState(getString(R.string.autofill_app_unverified_message, appLabel))
            return
        }

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            !VaultAutofillMatcher.hasStrongBiometrics(this)
        ) {
            showOpenQuarkState(getString(R.string.autofill_locked_message))
            return
        }

        val readyAccounts = VaultAutofillMatcher.findReadyAccounts(this)
        if (readyAccounts.isEmpty()) {
            val message = if (VaultAutofillMatcher.hasIntegrityFailure(this)) {
                getString(R.string.autofill_integrity_check_message)
            } else {
                getString(R.string.autofill_locked_message)
            }
            showOpenQuarkState(message)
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
                            appLabel = appLabel,
                            verifiedSignerDigest = verifiedSignerDigest,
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
        dalVerificationThread?.interrupt()
        dalVerificationThread = null
        clearPendingMatches()
        super.onDestroy()
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun startBiometricPrompt(
        prepared: VaultKeyPrepareResult.Ready,
        account: AutofillAccountCandidate,
        target: AutofillTarget,
        appLabel: String,
        verifiedSignerDigest: String?,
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
                        appLabel = appLabel,
                        verifiedSignerDigest = verifiedSignerDigest,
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
        appLabel: String,
        verifiedSignerDigest: String?,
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

        val headPinResult = VaultAutofillReader.readHeadPin(this, account.accountKey)
        val readResult = try {
            VaultAutofillReader.openSnapshot(account.snapshot, vaultKey, headPinResult)
        } finally {
            VaultCrypto.wipe(vaultKey)
        }

        if (readResult !is VaultReadResult.Success) {
            val message = if (readResult is VaultReadResult.IntegrityFailed) {
                getString(R.string.autofill_integrity_check_message)
            } else {
                getString(R.string.autofill_locked_message)
            }
            showOpenQuarkState(message)
            return
        }

        when (target) {
            is AutofillTarget.WebDomain -> {
                val matches = VaultAutofillMatcher.match(target, readResult.items)
                deliverMatchesOrNoMatch(matches, target.displayTarget, usernameId, passwordId)
            }
            is AutofillTarget.NativeApp -> {
                if (verifiedSignerDigest == null) {
                    showOpenQuarkState(
                        getString(R.string.autofill_app_unverified_message, appLabel),
                    )
                    return
                }
                handleNativeAppUnlocked(
                    account = account,
                    target = target,
                    appLabel = appLabel,
                    verifiedSignerDigest = verifiedSignerDigest,
                    items = readResult.items,
                    usernameId = usernameId,
                    passwordId = passwordId,
                )
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun handleNativeAppUnlocked(
        account: AutofillAccountCandidate,
        target: AutofillTarget.NativeApp,
        appLabel: String,
        verifiedSignerDigest: String,
        items: List<VaultOpenedItem>,
        usernameId: AutofillId?,
        passwordId: AutofillId?,
    ) {
        val candidateDomains = VaultAutofillDigitalAssetLinks.extractCandidateDomains(
            context = this,
            packageName = target.packageName,
            items = items,
        )
        val cachedDomains = VaultAutofillDigitalAssetLinks.cachedVerifiedDomains(
            context = this,
            packageName = target.packageName,
            signerDigestHex = verifiedSignerDigest,
            candidateDomains = candidateDomains,
        )
        val cachedResolver = VerifiedAppDomainResolver(
            context = this,
            accountKey = account.accountKey,
            expectedPackageName = target.packageName,
            verifiedSignerDigest = verifiedSignerDigest,
            verifiedDalDomains = cachedDomains,
        )
        val immediateMatches = VaultAutofillMatcher.match(target, items, cachedResolver)
        if (immediateMatches.isNotEmpty()) {
            deliverMatchesOrNoMatch(immediateMatches, appLabel, usernameId, passwordId)
            return
        }

        val uncached = VaultAutofillDigitalAssetLinks.uncachedCandidates(
            context = this,
            packageName = target.packageName,
            signerDigestHex = verifiedSignerDigest,
            candidateDomains = candidateDomains,
        )
        if (uncached.isEmpty()) {
            showFirstTimeLinkFlow(
                account = account,
                target = target,
                appLabel = appLabel,
                verifiedSignerDigest = verifiedSignerDigest,
                items = items,
                usernameId = usernameId,
                passwordId = passwordId,
            )
            return
        }

        // Verify uncached candidate Digital Asset Links domains off the main thread.
        hideInteractivePanels()
        messageView.text = getString(R.string.autofill_checking_app_message, appLabel)
        messageView.visibility = View.VISIBLE

        val appContext = applicationContext
        val worker = Thread {
            val verifiedDomains = VaultAutofillDigitalAssetLinks.verifyCandidates(
                context = appContext,
                packageName = target.packageName,
                signerDigestHex = verifiedSignerDigest,
                candidateDomains = uncached,
            )
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                val allVerifiedDomains = (cachedDomains + verifiedDomains).distinct()
                val verifiedResolver = VerifiedAppDomainResolver(
                    context = this,
                    accountKey = account.accountKey,
                    expectedPackageName = target.packageName,
                    verifiedSignerDigest = verifiedSignerDigest,
                    verifiedDalDomains = allVerifiedDomains,
                )
                val dalMatches = VaultAutofillMatcher.match(target, items, verifiedResolver)
                if (dalMatches.isNotEmpty()) {
                    deliverMatchesOrNoMatch(dalMatches, appLabel, usernameId, passwordId)
                } else {
                    showFirstTimeLinkFlow(
                        account = account,
                        target = target,
                        appLabel = appLabel,
                        verifiedSignerDigest = verifiedSignerDigest,
                        items = items,
                        usernameId = usernameId,
                        passwordId = passwordId,
                    )
                }
            }
        }
        dalVerificationThread = worker
        worker.start()
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun deliverMatchesOrNoMatch(
        matches: List<VaultOpenedItem>,
        displayTarget: String,
        usernameId: AutofillId?,
        passwordId: AutofillId?,
    ) {
        when {
            matches.isEmpty() -> {
                showOpenQuarkState(getString(R.string.autofill_no_match_message, displayTarget))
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
        hideInteractivePanels()
        pendingMatches = matches
        messageView.text = getString(R.string.autofill_choose_login_message)
        messageView.visibility = View.VISIBLE
        cancelButton.text = getString(R.string.autofill_cancel_action)
        cancelButton.setOnClickListener { finishCanceled() }
        renderEntryRows(
            entries = matches,
            includeHostInSubtitle = false,
            onChoose = { chosen -> returnFilledDataset(chosen.data, usernameId, passwordId) },
        )
        listScrollView.visibility = View.VISIBLE
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun showFirstTimeLinkFlow(
        account: AutofillAccountCandidate,
        target: AutofillTarget.NativeApp,
        appLabel: String,
        verifiedSignerDigest: String,
        items: List<VaultOpenedItem>,
        usernameId: AutofillId?,
        passwordId: AutofillId?,
    ) {
        val candidates = items
            .filter {
                it.data.kind == VaultItemKind.ENTRY &&
                    it.data.matchMode != VaultMatchMode.NEVER
            }
            .sortedBy { it.data.name.lowercase() }
        if (candidates.isEmpty()) {
            showOpenQuarkState(getString(R.string.autofill_no_match_message, appLabel))
            return
        }

        hideInteractivePanels()
        fillableEntries = candidates
        messageView.text = getString(R.string.autofill_choose_link_login_message, appLabel)
        messageView.visibility = View.VISIBLE
        cancelButton.text = getString(R.string.autofill_cancel_action)
        cancelButton.setOnClickListener { finishCanceled() }

        fun applyFilter(rawQuery: String) {
            val q = rawQuery.trim().lowercase()
            val filtered = if (q.isEmpty()) {
                fillableEntries
            } else {
                fillableEntries.filter { item ->
                    item.data.name.lowercase().contains(q) ||
                        item.data.urlHost.contains(q) ||
                        item.data.username.lowercase().contains(q)
                }
            }
            if (filtered.isEmpty()) {
                listContainer.removeAllViews()
                val emptyText = TextView(this).apply {
                    text = getString(R.string.autofill_search_empty_message)
                    setPadding(0, 16, 0, 16)
                }
                listContainer.addView(emptyText)
            } else {
                renderEntryRows(
                    entries = filtered,
                    includeHostInSubtitle = true,
                    onChoose = { chosen ->
                        showLinkConfirmation(
                            account = account,
                            target = target,
                            appLabel = appLabel,
                            verifiedSignerDigest = verifiedSignerDigest,
                            chosen = chosen,
                            usernameId = usernameId,
                            passwordId = passwordId,
                        )
                    },
                )
            }
        }

        detachSearchWatcher()
        searchInput.setText("")
        val watcher = object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(s: Editable?) {
                applyFilter(s?.toString() ?: "")
            }
        }
        searchWatcher = watcher
        searchInput.addTextChangedListener(watcher)
        searchInput.visibility = View.VISIBLE
        applyFilter("")
        listScrollView.visibility = View.VISIBLE
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun showLinkConfirmation(
        account: AutofillAccountCandidate,
        target: AutofillTarget.NativeApp,
        appLabel: String,
        verifiedSignerDigest: String,
        chosen: VaultOpenedItem,
        usernameId: AutofillId?,
        passwordId: AutofillId?,
    ) {
        hideInteractivePanels()
        val entryTitle = chosen.data.name.trim().ifEmpty {
            getString(R.string.autofill_saved_login_fallback)
        }
        val username = chosen.data.username.trim()
        // Never show passwords in confirmation copy.
        val entrySummary = if (username.isNotEmpty()) "$entryTitle ($username)" else entryTitle

        messageView.text = getString(R.string.autofill_link_confirm_title, appLabel)
        messageView.visibility = View.VISIBLE
        confirmDetailView.text = getString(
            R.string.autofill_link_confirm_detail,
            entrySummary,
            appLabel,
        )
        confirmDetailView.visibility = View.VISIBLE
        linkActionsContainer.visibility = View.VISIBLE

        linkRememberButton.setOnClickListener {
            VaultAutofillAppLinksStore.record(
                context = this,
                accountKey = account.accountKey,
                itemId = chosen.id,
                packageName = target.packageName,
                signerDigestHex = verifiedSignerDigest,
                label = appLabel,
            )
            returnFilledDataset(chosen.data, usernameId, passwordId)
        }
        linkOnceButton.setOnClickListener {
            returnFilledDataset(chosen.data, usernameId, passwordId)
        }
        cancelButton.text = getString(R.string.autofill_back_action)
        cancelButton.setOnClickListener {
            showFirstTimeLinkFlow(
                account = account,
                target = target,
                appLabel = appLabel,
                verifiedSignerDigest = verifiedSignerDigest,
                items = fillableEntries,
                usernameId = usernameId,
                passwordId = passwordId,
            )
        }
    }

    private fun renderEntryRows(
        entries: List<VaultOpenedItem>,
        includeHostInSubtitle: Boolean,
        onChoose: (VaultOpenedItem) -> Unit,
    ) {
        listContainer.removeAllViews()
        val inflater = LayoutInflater.from(this)
        for (entry in entries) {
            val row = inflater.inflate(R.layout.autofill_dataset_item, listContainer, false)
            val titleView = row.findViewById<TextView>(R.id.autofill_item_title)
            val subtitleView = row.findViewById<TextView>(R.id.autofill_item_subtitle)
            // Picker rows show only entry name, host, and username — never password.
            titleView.text = entry.data.name.trim().ifEmpty {
                getString(R.string.autofill_saved_login_fallback)
            }
            val subtitleParts = ArrayList<String>(2)
            if (includeHostInSubtitle && entry.data.urlHost.isNotEmpty()) {
                subtitleParts.add(entry.data.urlHost)
            }
            val username = entry.data.username.trim()
            if (username.isNotEmpty()) {
                subtitleParts.add(username)
            }
            if (subtitleParts.isEmpty()) {
                subtitleView.visibility = View.GONE
            } else {
                subtitleView.visibility = View.VISIBLE
                subtitleView.text = subtitleParts.joinToString(" · ")
            }
            row.isClickable = true
            row.isFocusable = true
            row.setOnClickListener { onChoose(entry) }
            listContainer.addView(row)
        }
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

    private fun hideInteractivePanels() {
        searchInput.visibility = View.GONE
        confirmDetailView.visibility = View.GONE
        listScrollView.visibility = View.GONE
        linkActionsContainer.visibility = View.GONE
        openQuarkButton.visibility = View.GONE
    }

    private fun showOpenQuarkState(message: String) {
        clearPendingMatches()
        hideInteractivePanels()
        messageView.text = message
        messageView.visibility = View.VISIBLE
        openQuarkButton.visibility = View.VISIBLE
        cancelButton.text = getString(R.string.autofill_cancel_action)
        cancelButton.setOnClickListener { finishCanceled() }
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

    private fun detachSearchWatcher() {
        val watcher = searchWatcher
        if (watcher != null && ::searchInput.isInitialized) {
            searchInput.removeTextChangedListener(watcher)
        }
        searchWatcher = null
    }

    private fun clearPendingMatches() {
        pendingMatches = emptyList()
        fillableEntries = emptyList()
        detachSearchWatcher()
        if (::searchInput.isInitialized) {
            searchInput.setText("")
        }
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
