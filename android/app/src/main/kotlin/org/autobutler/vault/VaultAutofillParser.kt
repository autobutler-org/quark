// cspell:ignore passwd totp
package org.autobutler.vault

import android.app.assist.AssistStructure
import android.os.Build
import android.text.InputType
import android.view.View
import android.view.autofill.AutofillId
import androidx.annotation.RequiresApi

/** Role assigned to a candidate input node in an `AssistStructure`. */
enum class AutofillFieldKind {
    USERNAME,
    PASSWORD,
    IGNORED,
    UNKNOWN,
}

/**
 * Confidence rank of a field classification so explicit `autofillHints` always
 * beat HTML attributes, `inputType`, and text heuristics (#3600).
 */
enum class AutofillFieldConfidence(val rank: Int) {
    NONE(0),
    HEURISTIC(1),
    INPUT_TYPE(2),
    HTML_ATTRIBUTE(3),
    EXPLICIT_HINT(4),
}

/** Result of classifying one candidate input field. */
data class AutofillFieldClassification(
    val kind: AutofillFieldKind,
    val confidence: AutofillFieldConfidence,
)

/**
 * Pure data snapshot of one fillable view node extracted from an
 * `AssistStructure`, separated from Android view types for clarity and testing.
 */
data class AutofillFieldCandidate(
    val index: Int,
    val autofillHints: List<String> = emptyList(),
    val inputType: Int = 0,
    val idEntry: String? = null,
    val hint: String? = null,
    val contentDescription: String? = null,
    val htmlTag: String? = null,
    val htmlType: String? = null,
    val htmlAutocomplete: String? = null,
    val webDomain: String? = null,
    val webScheme: String? = null,
    val isVisible: Boolean = true,
    val isFocusable: Boolean = true,
    val isEnabled: Boolean = true,
    val isFocused: Boolean = false,
)

/** Selected indices and raw web origin from [VaultAutofillParser.selectFields]. */
data class ParsedAutofillSelection(
    val usernameIndex: Int?,
    val passwordIndex: Int?,
    val webDomain: String?,
    val webScheme: String,
) {
    val hasFillableFields: Boolean get() = usernameIndex != null || passwordIndex != null
}

/**
 * Parsed Android login form ready for target resolution and dataset creation
 * (#3600).
 */
@RequiresApi(Build.VERSION_CODES.O)
data class ParsedAutofillForm(
    val requestingPackage: String,
    val usernameId: AutofillId?,
    val passwordId: AutofillId?,
    val webDomain: String?,
    val webScheme: String,
) {
    val hasFillableFields: Boolean get() = usernameId != null || passwordId != null
}

/**
 * Walks an Android `AssistStructure` to find visible, focusable username and
 * password fields and extract their `webDomain` (#3600, #3706).
 *
 * Classification order:
 * 1. Explicit `autofillHints` (`username`, `emailAddress`, `password`, etc.).
 * 2. Browser `htmlInfo` attributes (`type`, `autocomplete`).
 * 3. Android `inputType` variations (password and email variations).
 * 4. `idEntry`, `hint`, and `contentDescription` keyword heuristics.
 *
 * Anti-phishing rules enforced here:
 * - Invisible, non-focusable, or disabled fields are skipped and never filled.
 * - Conflicting `webDomain` values between selected fields fail closed.
 * - Browser trust verification happens next in [VaultAutofillBrowsers] and
 *   [VaultAutofillMatcher].
 */
object VaultAutofillParser {
    private val PASSWORD_HINTS = setOf(
        "password",
        "newPassword",
        "current-password",
        "new-password",
    ).map { it.lowercase() }.toSet()

    private val USERNAME_HINTS = setOf(
        "username",
        "emailAddress",
        "email",
        "newUsername",
    ).map { it.lowercase() }.toSet()

    private val IGNORED_HINTS = setOf(
        "creditCardNumber",
        "creditCardExpirationDate",
        "creditCardExpirationDay",
        "creditCardExpirationMonth",
        "creditCardExpirationYear",
        "creditCardSecurityCode",
        "phone",
        "phoneNumber",
        "postalAddress",
        "postalCode",
        "smsOTPCode",
        "2faAppOTPCode",
        "oneTimeCode",
        "personName",
    ).map { it.lowercase() }.toSet()

    private val IGNORED_HTML_TYPES = setOf(
        "hidden",
        "submit",
        "button",
        "reset",
        "checkbox",
        "radio",
        "file",
        "search",
        "tel",
        "number",
        "date",
        "datetime-local",
        "month",
        "week",
        "time",
        "range",
        "color",
        "image",
    )

    private val IGNORED_HEURISTIC_TERMS = listOf(
        "search",
        "query",
        "filter",
        "captcha",
        "otp",
        "totp",
        "verification",
        "coupon",
        "promo",
    )

    private val PASSWORD_HEURISTIC_TERMS = listOf(
        "password",
        "passwd",
        "passcode",
        "pwd",
    )

    private val USERNAME_HEURISTIC_TERMS = listOf(
        "username",
        "user_name",
        "userid",
        "user_id",
        "email",
        "e-mail",
        "login",
        "account",
    )

    /** Walks [structure] and returns the parsed login form, or `null` if none. */
    @RequiresApi(Build.VERSION_CODES.O)
    fun parse(structure: AssistStructure): ParsedAutofillForm? {
        val requestingPackage = structure.activityComponent?.packageName
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: return null

        val ids = ArrayList<AutofillId>()
        val candidates = ArrayList<AutofillFieldCandidate>()

        for (i in 0 until structure.windowNodeCount) {
            val root = structure.getWindowNodeAt(i).rootViewNode ?: continue
            collectNodes(
                node = root,
                ancestorVisible = true,
                ancestorDomain = null,
                ancestorScheme = null,
                ids = ids,
                candidates = candidates,
            )
        }

        val selection = selectFields(candidates)
        if (!selection.hasFillableFields) return null

        return ParsedAutofillForm(
            requestingPackage = requestingPackage,
            usernameId = selection.usernameIndex?.let { ids[it] },
            passwordId = selection.passwordIndex?.let { ids[it] },
            webDomain = selection.webDomain,
            webScheme = selection.webScheme,
        )
    }

    /** Classifies a single [candidate] field without Android view dependencies. */
    fun classify(candidate: AutofillFieldCandidate): AutofillFieldClassification {
        if (!candidate.isVisible || !candidate.isFocusable || !candidate.isEnabled) {
            return AutofillFieldClassification(AutofillFieldKind.IGNORED, AutofillFieldConfidence.NONE)
        }

        // 1. Explicit autofillHints always take top priority.
        if (candidate.autofillHints.isNotEmpty()) {
            val normalizedHints = candidate.autofillHints.map { it.trim().lowercase() }
            if (normalizedHints.any { it in PASSWORD_HINTS }) {
                return AutofillFieldClassification(
                    AutofillFieldKind.PASSWORD,
                    AutofillFieldConfidence.EXPLICIT_HINT,
                )
            }
            if (normalizedHints.any { it in USERNAME_HINTS }) {
                return AutofillFieldClassification(
                    AutofillFieldKind.USERNAME,
                    AutofillFieldConfidence.EXPLICIT_HINT,
                )
            }
            if (normalizedHints.any { it in IGNORED_HINTS }) {
                return AutofillFieldClassification(
                    AutofillFieldKind.IGNORED,
                    AutofillFieldConfidence.EXPLICIT_HINT,
                )
            }
        }

        // 2. HTML input attributes from browsers and WebViews.
        val htmlTag = candidate.htmlTag?.lowercase()
        val htmlType = candidate.htmlType?.lowercase()
        if (htmlTag == "input") {
            if (htmlType in IGNORED_HTML_TYPES) {
                return AutofillFieldClassification(
                    AutofillFieldKind.IGNORED,
                    AutofillFieldConfidence.HTML_ATTRIBUTE,
                )
            }
            if (htmlType == "password") {
                return AutofillFieldClassification(
                    AutofillFieldKind.PASSWORD,
                    AutofillFieldConfidence.HTML_ATTRIBUTE,
                )
            }
            val autocompleteTokens = candidate.htmlAutocomplete
                ?.lowercase()
                ?.split(' ', '\t', '\n', '\r')
                ?.filter { it.isNotEmpty() }
                ?: emptyList()
            if (autocompleteTokens.any { it == "current-password" || it == "new-password" }) {
                return AutofillFieldClassification(
                    AutofillFieldKind.PASSWORD,
                    AutofillFieldConfidence.HTML_ATTRIBUTE,
                )
            }
            if (autocompleteTokens.any { it == "username" || it == "email" }) {
                return AutofillFieldClassification(
                    AutofillFieldKind.USERNAME,
                    AutofillFieldConfidence.HTML_ATTRIBUTE,
                )
            }
            if (htmlType == "email") {
                return AutofillFieldClassification(
                    AutofillFieldKind.USERNAME,
                    AutofillFieldConfidence.HTML_ATTRIBUTE,
                )
            }
        }

        // 3. Android InputType variations.
        val inputClass = candidate.inputType and InputType.TYPE_MASK_CLASS
        val variation = candidate.inputType and InputType.TYPE_MASK_VARIATION
        if (inputClass == InputType.TYPE_CLASS_TEXT) {
            when (variation) {
                InputType.TYPE_TEXT_VARIATION_PASSWORD,
                InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD,
                InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD,
                -> return AutofillFieldClassification(
                    AutofillFieldKind.PASSWORD,
                    AutofillFieldConfidence.INPUT_TYPE,
                )
                InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
                InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS,
                -> return AutofillFieldClassification(
                    AutofillFieldKind.USERNAME,
                    AutofillFieldConfidence.INPUT_TYPE,
                )
            }
        } else if (inputClass == InputType.TYPE_CLASS_NUMBER &&
            variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD
        ) {
            return AutofillFieldClassification(
                AutofillFieldKind.PASSWORD,
                AutofillFieldConfidence.INPUT_TYPE,
            )
        }

        // 4. idEntry, hint, and contentDescription heuristics.
        val combinedText = listOfNotNull(
            candidate.idEntry,
            candidate.hint,
            candidate.contentDescription,
        ).joinToString(" ").lowercase()

        if (combinedText.isBlank()) {
            return AutofillFieldClassification(AutofillFieldKind.UNKNOWN, AutofillFieldConfidence.NONE)
        }
        if (IGNORED_HEURISTIC_TERMS.any { combinedText.contains(it) }) {
            return AutofillFieldClassification(
                AutofillFieldKind.IGNORED,
                AutofillFieldConfidence.HEURISTIC,
            )
        }
        if (PASSWORD_HEURISTIC_TERMS.any { combinedText.contains(it) }) {
            return AutofillFieldClassification(
                AutofillFieldKind.PASSWORD,
                AutofillFieldConfidence.HEURISTIC,
            )
        }
        if (USERNAME_HEURISTIC_TERMS.any { combinedText.contains(it) }) {
            return AutofillFieldClassification(
                AutofillFieldKind.USERNAME,
                AutofillFieldConfidence.HEURISTIC,
            )
        }

        return AutofillFieldClassification(AutofillFieldKind.UNKNOWN, AutofillFieldConfidence.NONE)
    }

    /**
     * Picks the best username and password candidate indices and resolves the
     * shared web domain (failing closed if the selected fields report
     * conflicting web domains).
     */
    fun selectFields(candidates: List<AutofillFieldCandidate>): ParsedAutofillSelection {
        var bestUser: Pair<AutofillFieldCandidate, AutofillFieldConfidence>? = null
        var bestPass: Pair<AutofillFieldCandidate, AutofillFieldConfidence>? = null

        for (candidate in candidates) {
            val classification = classify(candidate)
            when (classification.kind) {
                AutofillFieldKind.USERNAME -> {
                    bestUser = pickBetter(bestUser, candidate, classification.confidence)
                }
                AutofillFieldKind.PASSWORD -> {
                    bestPass = pickBetter(bestPass, candidate, classification.confidence)
                }
                AutofillFieldKind.IGNORED,
                AutofillFieldKind.UNKNOWN,
                -> Unit
            }
        }

        val selected = listOfNotNull(bestUser?.first, bestPass?.first)
        val distinctDomains = selected
            .mapNotNull { it.webDomain?.trim()?.lowercase()?.takeIf { d -> d.isNotEmpty() } }
            .distinct()

        // Cross-origin iframe mismatch between username and password fields
        // fails closed by dropping webDomain.
        val resolvedDomain = if (distinctDomains.size == 1) distinctDomains[0] else null
        val rawScheme = selected
            .firstOrNull { !it.webScheme.isNullOrBlank() }
            ?.webScheme
            ?.trim()
            ?.lowercase()
        val resolvedScheme = if (rawScheme == "http" || rawScheme == "https") rawScheme else "https"

        return ParsedAutofillSelection(
            usernameIndex = bestUser?.first?.index,
            passwordIndex = bestPass?.first?.index,
            webDomain = resolvedDomain,
            webScheme = resolvedScheme,
        )
    }

    private fun pickBetter(
        current: Pair<AutofillFieldCandidate, AutofillFieldConfidence>?,
        candidate: AutofillFieldCandidate,
        confidence: AutofillFieldConfidence,
    ): Pair<AutofillFieldCandidate, AutofillFieldConfidence> {
        if (current == null) return candidate to confidence
        val (prevCandidate, prevConfidence) = current
        if (confidence.rank != prevConfidence.rank) {
            return if (confidence.rank > prevConfidence.rank) candidate to confidence else current
        }
        if (candidate.isFocused && !prevCandidate.isFocused) {
            return candidate to confidence
        }
        return current
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun collectNodes(
        node: AssistStructure.ViewNode,
        ancestorVisible: Boolean,
        ancestorDomain: String?,
        ancestorScheme: String?,
        ids: MutableList<AutofillId>,
        candidates: MutableList<AutofillFieldCandidate>,
    ) {
        val visible = ancestorVisible && node.visibility == View.VISIBLE
        val nodeDomain = node.webDomain?.trim()?.takeIf { it.isNotEmpty() } ?: ancestorDomain
        val rawNodeScheme = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            node.webScheme?.trim()?.takeIf { it.isNotEmpty() }
        } else {
            null
        }
        val nodeScheme = rawNodeScheme ?: ancestorScheme

        val autofillId = node.autofillId
        val fillableType = node.autofillType == View.AUTOFILL_TYPE_TEXT ||
            node.autofillType == View.AUTOFILL_TYPE_LIST
        if (autofillId != null && fillableType && visible && node.isFocusable && node.isEnabled) {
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
            val index = ids.size
            ids.add(autofillId)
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
        }

        for (i in 0 until node.childCount) {
            val child = node.getChildAt(i) ?: continue
            collectNodes(
                node = child,
                ancestorVisible = visible,
                ancestorDomain = nodeDomain,
                ancestorScheme = nodeScheme,
                ids = ids,
                candidates = candidates,
            )
        }
    }
}
