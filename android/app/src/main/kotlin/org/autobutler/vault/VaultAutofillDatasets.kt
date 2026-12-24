package org.autobutler.vault

import android.content.Context
import android.content.IntentSender
import android.os.Build
import android.service.autofill.Dataset
import android.service.autofill.Field
import android.service.autofill.Presentations
import android.view.View
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import org.autobutler.R

/**
 * Shared `Dataset` and `RemoteViews` builder for `QuarkAutofillService` and
 * `AutofillUnlockActivity` (#3600).
 *
 * Dataset presentations never include a password: only the entry name (or
 * action title) and username (or target domain/subtitle) are rendered.
 */
@RequiresApi(Build.VERSION_CODES.O)
object VaultAutofillDatasets {
    /**
     * Builds an unauthenticated or biometric-gated placeholder dataset whose
     * [authentication] `IntentSender` launches `AutofillUnlockActivity`.
     * Carries no credential values.
     */
    fun buildAuthenticatedDataset(
        context: Context,
        title: String,
        subtitle: String?,
        usernameId: AutofillId?,
        passwordId: AutofillId?,
        authentication: IntentSender,
    ): Dataset? {
        val fields = ArrayList<Pair<AutofillId, AutofillValue?>>(2)
        if (usernameId != null) fields.add(usernameId to null)
        if (passwordId != null) fields.add(passwordId to null)
        if (fields.isEmpty()) return null

        val presentation = buildPresentation(context, title, subtitle)
        return buildDataset(presentation, fields, authentication)
    }

    /**
     * Builds a filled dataset for [entry] after biometric authentication.
     *
     * The presentation displays only the entry's display name and username —
     * never its password.
     */
    fun buildFilledDataset(
        context: Context,
        entry: VaultItemData,
        usernameId: AutofillId?,
        passwordId: AutofillId?,
    ): Dataset? {
        val fields = ArrayList<Pair<AutofillId, AutofillValue?>>(2)
        if (usernameId != null) {
            fields.add(usernameId to AutofillValue.forText(entry.username))
        }
        if (passwordId != null) {
            fields.add(passwordId to AutofillValue.forText(entry.password))
        }
        if (fields.isEmpty()) return null

        val title = entry.name.trim().ifEmpty {
            context.getString(R.string.autofill_saved_login_fallback)
        }
        val subtitle = entry.username.trim().ifEmpty { null }
        val presentation = buildPresentation(context, title, subtitle)
        return buildDataset(presentation, fields, authentication = null)
    }

    private fun buildPresentation(
        context: Context,
        title: String,
        subtitle: String?,
    ): RemoteViews = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
        setTextViewText(R.id.autofill_item_title, title)
        if (subtitle.isNullOrEmpty()) {
            setViewVisibility(R.id.autofill_item_subtitle, View.GONE)
        } else {
            setViewVisibility(R.id.autofill_item_subtitle, View.VISIBLE)
            setTextViewText(R.id.autofill_item_subtitle, subtitle)
        }
    }

    private fun buildDataset(
        presentation: RemoteViews,
        fields: List<Pair<AutofillId, AutofillValue?>>,
        authentication: IntentSender?,
    ): Dataset {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val presentations = Presentations.Builder()
                .setMenuPresentation(presentation)
                .build()
            Dataset.Builder(presentations).apply {
                for ((id, value) in fields) {
                    val fieldBuilder = Field.Builder().setPresentations(presentations)
                    if (value != null) {
                        fieldBuilder.setValue(value)
                    }
                    setField(id, fieldBuilder.build())
                }
            }
        } else {
            @Suppress("DEPRECATION")
            Dataset.Builder(presentation).apply {
                for ((id, value) in fields) {
                    @Suppress("DEPRECATION")
                    setValue(id, value)
                }
            }
        }

        if (authentication != null) {
            builder.setAuthentication(authentication)
        }
        return builder.build()
    }
}
