package org.autobutler.vault

import android.app.assist.AssistStructure
import android.content.Context
import android.os.Build
import android.service.autofill.SaveInfo
import android.view.View
import androidx.annotation.RequiresApi
import org.autobutler.R
import java.util.Arrays

/**
 * Extracted login submission from an Android `SaveRequest` (#3602).
 *
 * Holds [password] in a mutable [CharArray] so callers can wipe it immediately
 * after handing it to [VaultAutofillSaveStore]. [toString] redacts all
 * credential fields.
 */
class ParsedAutofillSave(
    val requestingPackage: String,
    val webDomain: String?,
    val webScheme: String,
    val username: String,
    val password: CharArray,
) {
    /** Overwrites the password buffer with NUL characters. */
    fun wipe() {
        Arrays.fill(password, '\u0000')
    }

    override fun toString(): String =
        "ParsedAutofillSave(requestingPackage=$requestingPackage, redacted)"
}

/**
 * Builds `SaveInfo` for `onFillRequest` and extracts submitted credentials from
 * `SaveRequest.fillContexts` (#3602), reusing [VaultAutofillParser.classify]
 * and [VaultAutofillParser.selectFields] so fill and save share one field
 * classification implementation.
 *
 * Security invariants:
 * - Invisible view nodes are always skipped.
 * - Cross-origin `webDomain` mismatches fail closed (handled by
 *   [VaultAutofillParser.selectFields]).
 * - Temporary password buffers for non-selected fields are wiped immediately.
 * - Never logs credentials, usernames, or domains.
 */
object VaultAutofillSaveParser {
    /**
     * Builds a `SaveInfo` for [form] when it contains a password field.
     *
     * Uses `passwordId` as the required field and `usernameId` (when present)
     * as an optional field so Android offers to save both single-screen and
     * two-step/pre-filled-username login flows.
     */
    @RequiresApi(Build.VERSION_CODES.O)
    fun buildSaveInfo(
        context: Context,
        form: ParsedAutofillForm,
        targetDisplayName: String,
    ): SaveInfo? {
        val passwordId = form.passwordId ?: return null
        val usernameId = form.usernameId
        val saveType = if (usernameId != null) {
            SaveInfo.SAVE_DATA_TYPE_USERNAME or SaveInfo.SAVE_DATA_TYPE_PASSWORD
        } else {
            SaveInfo.SAVE_DATA_TYPE_PASSWORD
        }
        val builder = SaveInfo.Builder(saveType, arrayOf(passwordId))
        if (usernameId != null) {
            builder.setOptionalIds(arrayOf(usernameId))
        }
        val cleanTarget = targetDisplayName.trim()
        if (cleanTarget.isNotEmpty()) {
            builder.setDescription(
                context.getString(R.string.autofill_save_description, cleanTarget),
            )
        }
        return builder.build()
    }

    /**
     * Extracts a submitted login from `SaveRequest.fillContexts` structures
     * (ordered oldest to newest), supporting both single-screen forms and
     * two-step flows where the username appeared in an earlier context for the
     * same package and domain.
     *
     * Returns `null` when no non-blank password was submitted.
     */
    @RequiresApi(Build.VERSION_CODES.O)
    fun parse(structures: List<AssistStructure>): ParsedAutofillSave? {
        if (structures.isEmpty()) return null

        val extracted = ArrayList<ExtractedContext>(structures.size)
        try {
            for (structure in structures) {
                val parsed = extractContext(structure) ?: continue
                extracted.add(parsed)
            }

            // Pick the latest context that actually carries a non-blank password.
            val passwordIndex = extracted.indexOfLast { it.hasNonBlankPassword }
            if (passwordIndex < 0) return null

            val chosen = extracted[passwordIndex]
            var username = chosen.username.trim()
            if (username.isEmpty()) {
                for (i in passwordIndex - 1 downTo 0) {
                    val earlier = extracted[i]
                    if (earlier.requestingPackage != chosen.requestingPackage) continue
                    if (!domainsCompatible(earlier.webDomain, chosen.webDomain)) continue
                    val candidateUsername = earlier.username.trim()
                    if (candidateUsername.isNotEmpty()) {
                        username = candidateUsername
                        break
                    }
                }
            }

            val passwordCopy = chosen.password?.copyOf() ?: return null
            return ParsedAutofillSave(
                requestingPackage = chosen.requestingPackage,
                webDomain = chosen.webDomain,
                webScheme = chosen.webScheme,
                username = username,
                password = passwordCopy,
            )
        } finally {
            for (item in extracted) {
                item.wipe()
            }
        }
    }

    private class ExtractedContext(
        val requestingPackage: String,
        val webDomain: String?,
        val webScheme: String,
        val username: String,
        val password: CharArray?,
    ) {
        val hasNonBlankPassword: Boolean
            get() = password != null && password.any { !it.isWhitespace() }

        fun wipe() {
            password?.let { Arrays.fill(it, '\u0000') }
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun extractContext(structure: AssistStructure): ExtractedContext? {
        val requestingPackage = structure.activityComponent?.packageName
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: return null

        val candidates = ArrayList<AutofillFieldCandidate>()
        val values = ArrayList<CharArray?>()
        try {
            for (i in 0 until structure.windowNodeCount) {
                val root = structure.getWindowNodeAt(i).rootViewNode ?: continue
                collectNodes(
                    node = root,
                    ancestorVisible = true,
                    ancestorDomain = null,
                    ancestorScheme = null,
                    candidates = candidates,
                    values = values,
                )
            }

            val selection = VaultAutofillParser.selectFields(candidates)
            if (!selection.hasFillableFields) return null

            val usernameChars = selection.usernameIndex?.let { values[it] }
            val passwordChars = selection.passwordIndex?.let { values[it] }
            val username = if (usernameChars != null) String(usernameChars) else ""
            val passwordCopy = passwordChars?.copyOf()

            return ExtractedContext(
                requestingPackage = requestingPackage,
                webDomain = selection.webDomain,
                webScheme = selection.webScheme,
                username = username,
                password = passwordCopy,
            )
        } finally {
            for (buf in values) {
                buf?.let { Arrays.fill(it, '\u0000') }
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun collectNodes(
        node: AssistStructure.ViewNode,
        ancestorVisible: Boolean,
        ancestorDomain: String?,
        ancestorScheme: String?,
        candidates: MutableList<AutofillFieldCandidate>,
        values: MutableList<CharArray?>,
    ) {
        val visible = ancestorVisible && node.visibility == View.VISIBLE
        val nodeDomain = node.webDomain?.trim()?.takeIf { it.isNotEmpty() } ?: ancestorDomain
        val rawNodeScheme = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            node.webScheme?.trim()?.takeIf { it.isNotEmpty() }
        } else {
            null
        }
        val nodeScheme = rawNodeScheme ?: ancestorScheme

        val fillableType = node.autofillType == View.AUTOFILL_TYPE_TEXT ||
            node.autofillType == View.AUTOFILL_TYPE_LIST
        // Never read invisible decoy fields. Inputs disabled briefly on submit
        // are still eligible when visible and carrying text.
        if (visible && fillableType) {
            val chars = readNodeChars(node)
            val htmlInfo = node.htmlInfo
            val htmlTag = htmlInfo?.tag
            var htmlType: String? = null
            var htmlAutocomplete: String? = null
            htmlInfo?.attributes?.forEach { pair ->
                when (pair.first?.lowercase()) {
                    "type" -> htmlType = pair.second
                    "autocomplete" -> htmlAutocomplete = pair.second
                }
            }
            val index = candidates.size
            candidates.add(
                AutofillFieldCandidate(
                    index = index,
                    autofillHints = node.autofillHints?.filterNotNull() ?: emptyList(),
                    inputType = node.inputType,
                    idEntry = node.idEntry,
                    hint = node.hint,
                    contentDescription = node.contentDescription?.toString(),
                    htmlTag = htmlTag,
                    htmlType = htmlType,
                    htmlAutocomplete = htmlAutocomplete,
                    webDomain = nodeDomain,
                    webScheme = nodeScheme,
                    isVisible = true,
                    isFocusable = true,
                    isEnabled = true,
                    isFocused = node.isFocused,
                ),
            )
            values.add(chars)
        }

        for (i in 0 until node.childCount) {
            val child = node.getChildAt(i) ?: continue
            collectNodes(
                node = child,
                ancestorVisible = visible,
                ancestorDomain = nodeDomain,
                ancestorScheme = nodeScheme,
                candidates = candidates,
                values = values,
            )
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun readNodeChars(node: AssistStructure.ViewNode): CharArray? {
        val seq: CharSequence? = node.autofillValue
            ?.takeIf { it.isText }
            ?.textValue
            ?: node.text
        if (seq.isNullOrEmpty()) return null
        val out = CharArray(seq.length)
        for (i in seq.indices) {
            out[i] = seq[i]
        }
        return out
    }

    private fun domainsCompatible(a: String?, b: String?): Boolean {
        val cleanA = a?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        val cleanB = b?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        return cleanA == cleanB
    }
}
