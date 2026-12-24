// cspell:ignore totp
package org.autobutler.vault

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.util.GregorianCalendar
import java.util.TimeZone

/** Entry or folder, matching `VaultItemKind` in `lib/models/vault_item.dart`. */
enum class VaultItemKind(val jsonName: String) {
    ENTRY("entry"),
    FOLDER("folder"),
}

/** URL matching mode stored in Plaintext Layout 1 as `matchMode`. */
enum class VaultMatchMode(val jsonName: String) {
    BASE_DOMAIN("baseDomain"),
    HOST("host"),
    ORIGIN("origin"),
    STARTS_WITH("startsWith"),
    NEVER("never");

    companion object {
        /**
         * Reads a stored `matchMode`. Missing, `null`, non-string, or unknown
         * values read as [BASE_DOMAIN], matching `VaultMatchMode.parse` in Dart.
         */
        fun parse(raw: Any?): VaultMatchMode {
            if (raw !is String) return BASE_DOMAIN
            return entries.firstOrNull { it.jsonName == raw } ?: BASE_DOMAIN
        }
    }
}

/**
 * A custom field stored inside a decrypted vault entry (`VaultCustomField`).
 * [toString] redacts the label and value so secrets cannot leak into logs.
 */
data class VaultCustomField(
    val label: String,
    val value: String,
    val hidden: Boolean,
) {
    override fun toString(): String = "VaultCustomField(hidden=$hidden)"
}

/**
 * A native Android application linked to a decrypted vault login entry
 * (`androidApps` in `lib/models/vault_item.dart`, #3601).
 *
 * Matching always verifies both [packageName] and a valid 64-hex SHA-256
 * signing certificate digest from [sha256CertFingerprints]; never matches on
 * package name alone.
 */
data class VaultAndroidApp(
    val packageName: String,
    val sha256CertFingerprints: List<String>,
    val label: String = "",
) {
    /** Plain-words display name: [label] when present, else [packageName]. */
    val displayName: String get() = label.trim().ifEmpty { packageName }

    override fun toString(): String = "VaultAndroidApp(packageName=$packageName)"
}

/**
 * One decrypted vault item decoded from Plaintext Layout 1 JSON
 * (`VaultItemData` in `lib/models/vault_item.dart`, #3597).
 *
 * Missing or `null` optional fields default to empty, unknown keys are ignored,
 * and unknown `kind` values or fields with wrong types fail closed. [toString]
 * redacts all sensitive fields so secrets cannot leak through logs.
 */
data class VaultItemData(
    val kind: VaultItemKind,
    val name: String,
    val url: String = "",
    val username: String = "",
    val password: String = "",
    val notes: String = "",
    val totpSecret: String = "",
    val customFields: List<VaultCustomField> = emptyList(),
    val folderId: Long? = null,
    val matchMode: VaultMatchMode = VaultMatchMode.BASE_DOMAIN,
    val androidApps: List<VaultAndroidApp> = emptyList(),
) {
    /** Lowercased host of [url], matching `VaultItemData.urlHost`. */
    val urlHost: String get() = VaultHosts.hostOf(url)

    override fun toString(): String =
        "VaultItemData(kind=${kind.jsonName}, matchMode=${matchMode.jsonName}, redacted)"

    companion object {
        /**
         * Decodes Plaintext Layout 1 UTF-8 JSON bytes returned by
         * [VaultCrypto.openItem], returning `null` when malformed or rejected.
         */
        fun decode(plaintext: ByteArray): VaultItemData? = try {
            val text = Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(plaintext))
                .toString()
            fromJson(JSONObject(text))
        } catch (_: CharacterCodingException) {
            null
        } catch (_: JSONException) {
            null
        } catch (_: ClassCastException) {
            null
        }

        private fun fromJson(json: JSONObject): VaultItemData? {
            val kindName = json.optionalField<String>("kind") ?: VaultItemKind.ENTRY.jsonName
            val kind = VaultItemKind.entries.firstOrNull { it.jsonName == kindName } ?: return null

            val rawFields = json.optionalField<JSONArray>("customFields")
            val customFields = if (rawFields == null) {
                emptyList()
            } else {
                List(rawFields.length()) { index ->
                    val field = rawFields.get(index) as JSONObject
                    VaultCustomField(
                        label = field.optionalField<String>("label") ?: "",
                        value = field.optionalField<String>("value") ?: "",
                        hidden = field.optionalField<Boolean>("hidden") ?: false,
                    )
                }
            }

            val folderIdNumber = json.optionalField<Number>("folderId")
            val folderId = if (folderIdNumber == null) {
                null
            } else {
                if (folderIdNumber is Double && !folderIdNumber.isFinite()) return null
                if (folderIdNumber is Float && !folderIdNumber.isFinite()) return null
                folderIdNumber.toLong()
            }

            val rawApps = json.optionalField<JSONArray>("androidApps")
            val androidApps = if (rawApps == null) {
                emptyList()
            } else {
                val parsed = ArrayList<VaultAndroidApp>(rawApps.length())
                for (index in 0 until rawApps.length()) {
                    val appObj = rawApps.optJSONObject(index) ?: continue
                    val pkg = appObj.optionalField<String>("packageName")
                        ?.trim()
                        ?.takeIf { it.isNotEmpty() }
                        ?: continue
                    val rawFps = appObj.optionalField<JSONArray>("sha256CertFingerprints")
                    val fingerprints = ArrayList<String>()
                    if (rawFps != null) {
                        for (fpIndex in 0 until rawFps.length()) {
                            val fp = (rawFps.opt(fpIndex) as? String)?.trim()
                            if (!fp.isNullOrEmpty()) {
                                fingerprints.add(fp)
                            }
                        }
                    }
                    val label = appObj.optionalField<String>("label")?.trim() ?: ""
                    parsed.add(
                        VaultAndroidApp(
                            packageName = pkg,
                            sha256CertFingerprints = fingerprints,
                            label = label,
                        ),
                    )
                }
                parsed
            }

            return VaultItemData(
                kind = kind,
                name = json.optionalField<String>("name") ?: "",
                url = json.optionalField<String>("url") ?: "",
                username = json.optionalField<String>("username") ?: "",
                password = json.optionalField<String>("password") ?: "",
                notes = json.optionalField<String>("notes") ?: "",
                totpSecret = json.optionalField<String>("totpSecret") ?: "",
                customFields = customFields,
                folderId = folderId,
                matchMode = VaultMatchMode.parse(json.opt("matchMode")),
                androidApps = androidApps,
            )
        }
    }
}

/** A decrypted vault item paired with its Quark server item ID. */
data class VaultOpenedItem(
    val id: Long,
    val data: VaultItemData,
)

/** One ciphertext item from the shared autofill cache (`VaultCiphertext`). */
data class VaultCiphertextItem(
    val id: Long,
    val ciphertext: ByteArray,
    val nonce: ByteArray,
    val formatVersion: Int,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is VaultCiphertextItem) return false
        return id == other.id &&
            formatVersion == other.formatVersion &&
            ciphertext.contentEquals(other.ciphertext) &&
            nonce.contentEquals(other.nonce)
    }

    override fun hashCode(): Int {
        var result = id.hashCode()
        result = 31 * result + ciphertext.contentHashCode()
        result = 31 * result + nonce.contentHashCode()
        result = 31 * result + formatVersion
        return result
    }
}

/**
 * Decoded shared autofill cache snapshot written by `VaultAutofillCache.encode`
 * (`lib/services/vault_autofill_cache.dart`, #3596).
 */
data class VaultAutofillSnapshot(
    val schema: Int,
    val host: String,
    val username: String,
    val keyFingerprint: ByteArray,
    val syncedAtEpochMillis: Long,
    val items: List<VaultCiphertextItem>,
) {
    /** Whether this snapshot is older than [STALE_AFTER_MILLIS] at [nowEpochMillis]. */
    fun isStaleAt(nowEpochMillis: Long): Boolean =
        nowEpochMillis - syncedAtEpochMillis > STALE_AFTER_MILLIS

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is VaultAutofillSnapshot) return false
        return schema == other.schema &&
            host == other.host &&
            username == other.username &&
            keyFingerprint.contentEquals(other.keyFingerprint) &&
            syncedAtEpochMillis == other.syncedAtEpochMillis &&
            items == other.items
    }

    override fun hashCode(): Int {
        var result = schema
        result = 31 * result + host.hashCode()
        result = 31 * result + username.hashCode()
        result = 31 * result + keyFingerprint.contentHashCode()
        result = 31 * result + syncedAtEpochMillis.hashCode()
        result = 31 * result + items.hashCode()
        return result
    }

    companion object {
        /** Cache JSON schema version supported by this reader. */
        const val SCHEMA = 1

        /** Age threshold (7 days) after which the cache is considered stale. */
        const val STALE_AFTER_MILLIS = 7L * 24L * 60L * 60L * 1000L

        private val ISO_8601_UTC = Regex(
            "^(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2}):(\\d{2})(?:\\.(\\d{1,9}))?(Z|[+-]\\d{2}:\\d{2})$",
        )

        /**
         * Parses an encoded `vault-autofill/<accountKey>.json` payload, or
         * returns `null` when malformed or using an unsupported schema.
         */
        fun decode(raw: String): VaultAutofillSnapshot? = try {
            val root = JSONObject(raw)
            val schemaNum = root.optionalField<Number>("schema") ?: return null
            if (schemaNum.toDouble() != SCHEMA.toDouble()) return null
            val host = root.optionalField<String>("host")?.takeIf { it.isNotEmpty() } ?: return null
            val username = root.optionalField<String>("username")?.takeIf { it.isNotEmpty() }
                ?: return null
            val fpRaw = root.optionalField<String>("keyFingerprint") ?: return null
            val fingerprint = VaultCrypto.decodeBase64(fpRaw) ?: return null
            if (fingerprint.size != VaultCrypto.FINGERPRINT_BYTES) return null
            val syncedAtRaw = root.optionalField<String>("syncedAt") ?: return null
            val syncedAtMillis = parseIso8601UtcMillis(syncedAtRaw) ?: return null
            val itemsRaw = root.optionalField<JSONArray>("items") ?: return null

            val items = ArrayList<VaultCiphertextItem>(itemsRaw.length())
            for (i in 0 until itemsRaw.length()) {
                val entry = itemsRaw.get(i) as? JSONObject ?: return null
                val idNum = entry.optionalField<Number>("id") ?: return null
                val id = idNum.toLong()
                if (idNum.toDouble() != id.toDouble()) return null
                val ctRaw = entry.optionalField<String>("ciphertext") ?: return null
                val nonceRaw = entry.optionalField<String>("nonce") ?: return null
                val versionNum = entry.optionalField<Number>("formatVersion") ?: return null
                val version = versionNum.toInt()
                if (versionNum.toDouble() != version.toDouble()) return null
                val ciphertext = VaultCrypto.decodeBase64(ctRaw) ?: return null
                val nonce = VaultCrypto.decodeBase64(nonceRaw) ?: return null
                items.add(
                    VaultCiphertextItem(
                        id = id,
                        ciphertext = ciphertext,
                        nonce = nonce,
                        formatVersion = version,
                    ),
                )
            }

            VaultAutofillSnapshot(
                schema = SCHEMA,
                host = host,
                username = username,
                keyFingerprint = fingerprint,
                syncedAtEpochMillis = syncedAtMillis,
                items = items,
            )
        } catch (_: JSONException) {
            null
        } catch (_: ClassCastException) {
            null
        }

        /**
         * Parses an RFC 3339 / ISO-8601 timestamp into UTC epoch milliseconds
         * without requiring Android API 26 (`java.time`).
         */
        fun parseIso8601UtcMillis(raw: String): Long? {
            val match = ISO_8601_UTC.matchEntire(raw) ?: return null
            val year = match.groupValues[1].toInt()
            val month = match.groupValues[2].toInt()
            val day = match.groupValues[3].toInt()
            val hour = match.groupValues[4].toInt()
            val minute = match.groupValues[5].toInt()
            val second = match.groupValues[6].toInt()
            val fracRaw = match.groupValues[7]
            val millis = if (fracRaw.isEmpty()) {
                0
            } else {
                fracRaw.padEnd(3, '0').substring(0, 3).toInt()
            }
            val tz = match.groupValues[8]
            val tzOffsetMillis = if (tz == "Z") {
                0L
            } else {
                val sign = if (tz[0] == '-') -1L else 1L
                val tzHours = tz.substring(1, 3).toInt()
                val tzMinutes = tz.substring(4, 6).toInt()
                if (tzHours > 23 || tzMinutes > 59) return null
                sign * ((tzHours * 60L) + tzMinutes) * 60_000L
            }

            val calendar = GregorianCalendar(TimeZone.getTimeZone("UTC")).apply {
                isLenient = false
                clear()
                set(year, month - 1, day, hour, minute, second)
                set(GregorianCalendar.MILLISECOND, millis)
            }
            return try {
                calendar.timeInMillis - tzOffsetMillis
            } catch (_: IllegalArgumentException) {
                null
            }
        }
    }
}

private inline fun <reified T> JSONObject.optionalField(key: String): T? {
    val value = opt(key)
    return if (value == null || value === JSONObject.NULL) null else value as T
}
