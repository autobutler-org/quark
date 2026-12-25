// cspell:ignore totp
package org.autobutler.vault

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
        internal fun parse(raw: VaultJsonValue?): VaultMatchMode {
            val str = (raw as? VaultJsonValue.Str)?.value ?: return BASE_DOMAIN
            return entries.firstOrNull { it.jsonName == str } ?: BASE_DOMAIN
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
            val root = VaultJson.parse(text) as? VaultJsonValue.Obj ?: return null
            fromJson(root)
        } catch (_: CharacterCodingException) {
            null
        } catch (_: VaultJsonException) {
            null
        }

        private fun fromJson(json: VaultJsonValue.Obj): VaultItemData? {
            val kindName = json.optionalString("kind") ?: VaultItemKind.ENTRY.jsonName
            val kind = VaultItemKind.entries.firstOrNull { it.jsonName == kindName } ?: return null

            val customFields = when (val rawFields = json.fields["customFields"]) {
                null, VaultJsonValue.Null -> emptyList()
                is VaultJsonValue.Arr -> rawFields.items.map { elem ->
                    val field = elem as? VaultJsonValue.Obj ?: throw VaultJsonException("bad field")
                    VaultCustomField(
                        label = field.optionalString("label") ?: "",
                        value = field.optionalString("value") ?: "",
                        hidden = field.optionalBool("hidden") ?: false,
                    )
                }
                else -> throw VaultJsonException("customFields must be array")
            }

            val folderId = json.optionalLong("folderId")

            val androidApps = when (val rawApps = json.fields["androidApps"]) {
                null, VaultJsonValue.Null -> emptyList()
                is VaultJsonValue.Arr -> {
                    val parsed = ArrayList<VaultAndroidApp>(rawApps.items.size)
                    for (elem in rawApps.items) {
                        val appObj = elem as? VaultJsonValue.Obj ?: continue
                        val pkg = appObj.optionalString("packageName")
                            ?.trim()
                            ?.takeIf { it.isNotEmpty() }
                            ?: continue
                        val fingerprints = ArrayList<String>()
                        val rawFps = appObj.optionalArray("sha256CertFingerprints")
                        if (rawFps != null) {
                            for (fpElem in rawFps.items) {
                                val fp = (fpElem as? VaultJsonValue.Str)?.value?.trim()
                                if (!fp.isNullOrEmpty()) {
                                    fingerprints.add(fp)
                                }
                            }
                        }
                        val label = appObj.optionalString("label")?.trim() ?: ""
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
                else -> throw VaultJsonException("androidApps must be array")
            }

            return VaultItemData(
                kind = kind,
                name = json.optionalString("name") ?: "",
                url = json.optionalString("url") ?: "",
                username = json.optionalString("username") ?: "",
                password = json.optionalString("password") ?: "",
                notes = json.optionalString("notes") ?: "",
                totpSecret = json.optionalString("totpSecret") ?: "",
                customFields = customFields,
                folderId = folderId,
                matchMode = VaultMatchMode.parse(json.fields["matchMode"]),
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
 * (`lib/services/vault_autofill_cache.dart`, #3596, #5486).
 */
data class VaultAutofillSnapshot(
    val schema: Int,
    val host: String,
    val username: String,
    val keyFingerprint: ByteArray,
    val syncedAtEpochMillis: Long,
    val items: List<VaultCiphertextItem>,
    val counter: Long = 0L,
    val manifest: ByteArray? = null,
) {
    /** Whether this snapshot is older than [STALE_AFTER_MILLIS] at [nowEpochMillis]. */
    fun isStaleAt(nowEpochMillis: Long): Boolean =
        nowEpochMillis - syncedAtEpochMillis > STALE_AFTER_MILLIS

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is VaultAutofillSnapshot) return false
        val sameManifest = when {
            manifest == null && other.manifest == null -> true
            manifest != null && other.manifest != null -> manifest.contentEquals(other.manifest)
            else -> false
        }
        return schema == other.schema &&
            host == other.host &&
            username == other.username &&
            keyFingerprint.contentEquals(other.keyFingerprint) &&
            syncedAtEpochMillis == other.syncedAtEpochMillis &&
            counter == other.counter &&
            sameManifest &&
            items == other.items
    }

    override fun hashCode(): Int {
        var result = schema
        result = 31 * result + host.hashCode()
        result = 31 * result + username.hashCode()
        result = 31 * result + keyFingerprint.contentHashCode()
        result = 31 * result + syncedAtEpochMillis.hashCode()
        result = 31 * result + counter.hashCode()
        result = 31 * result + (manifest?.contentHashCode() ?: 0)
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
         *
         * Pre-#5486 cache files that omit `counter` and `manifest` decode with
         * `counter = 0` and `manifest = null`.
         */
        fun decode(raw: String): VaultAutofillSnapshot? = try {
            val root = VaultJson.parse(raw) as? VaultJsonValue.Obj ?: return null
            if (root.optionalExactLong("schema") != SCHEMA.toLong()) return null
            val host = root.optionalString("host")?.takeIf { it.isNotEmpty() } ?: return null
            val username = root.optionalString("username")?.takeIf { it.isNotEmpty() }
                ?: return null
            val fpRaw = root.optionalString("keyFingerprint") ?: return null
            val fingerprint = VaultCrypto.decodeBase64(fpRaw) ?: return null
            if (fingerprint.size != VaultCrypto.FINGERPRINT_BYTES) return null
            val syncedAtRaw = root.optionalString("syncedAt") ?: return null
            val syncedAtMillis = parseIso8601UtcMillis(syncedAtRaw) ?: return null

            val counter: Long = if (!root.fields.containsKey("counter")) {
                0L
            } else {
                val parsedCounter = root.requiredExactLong("counter")
                if (parsedCounter < 0L || parsedCounter > VaultIntegrity.MAX_SAFE_INT) return null
                parsedCounter
            }

            val manifest: ByteArray? = when (val rawManifest = root.fields["manifest"]) {
                null, VaultJsonValue.Null -> null
                is VaultJsonValue.Str -> {
                    if (rawManifest.value.isEmpty()) return null
                    val bytes = VaultCrypto.decodeBase64(rawManifest.value) ?: return null
                    if (bytes.isEmpty() || bytes.size > VaultIntegrity.MAX_MANIFEST_BYTES) {
                        return null
                    }
                    bytes
                }
                else -> return null
            }

            val itemsRaw = root.optionalArray("items") ?: return null
            val items = ArrayList<VaultCiphertextItem>(itemsRaw.items.size)
            for (element in itemsRaw.items) {
                val entry = element as? VaultJsonValue.Obj ?: return null
                val id = entry.optionalExactLong("id") ?: return null
                val ctRaw = entry.optionalString("ciphertext") ?: return null
                val nonceRaw = entry.optionalString("nonce") ?: return null
                val versionLong = entry.optionalExactLong("formatVersion") ?: return null
                if (versionLong < Int.MIN_VALUE.toLong() || versionLong > Int.MAX_VALUE.toLong()) {
                    return null
                }
                val ciphertext = VaultCrypto.decodeBase64(ctRaw) ?: return null
                val nonce = VaultCrypto.decodeBase64(nonceRaw) ?: return null
                items.add(
                    VaultCiphertextItem(
                        id = id,
                        ciphertext = ciphertext,
                        nonce = nonce,
                        formatVersion = versionLong.toInt(),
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
                counter = counter,
                manifest = manifest,
            )
        } catch (_: VaultJsonException) {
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

internal class VaultJsonException(message: String) : Exception(message)

/**
 * Self-contained strict RFC 8259 JSON AST keeping booleans distinct from
 * numbers and exact 64-bit integers distinct from floating-point numbers, with
 * zero dependency on `org.json` so Android API 24+ and plain JVM unit tests
 * run the exact same decoder.
 */
internal sealed interface VaultJsonValue {
    data object Null : VaultJsonValue
    data class Bool(val value: Boolean) : VaultJsonValue
    data class IntNum(val value: Long) : VaultJsonValue
    data class FloatNum(val value: Double) : VaultJsonValue
    data class Str(val value: String) : VaultJsonValue
    data class Arr(val items: List<VaultJsonValue>) : VaultJsonValue
    data class Obj(val fields: Map<String, VaultJsonValue>) : VaultJsonValue {
        fun optionalString(key: String): String? = when (val v = fields[key]) {
            null, Null -> null
            is Str -> v.value
            else -> throw VaultJsonException("expected string for $key")
        }

        fun optionalBool(key: String): Boolean? = when (val v = fields[key]) {
            null, Null -> null
            is Bool -> v.value
            else -> throw VaultJsonException("expected boolean for $key")
        }

        fun optionalArray(key: String): Arr? = when (val v = fields[key]) {
            null, Null -> null
            is Arr -> v
            else -> throw VaultJsonException("expected array for $key")
        }

        fun optionalLong(key: String): Long? = when (val v = fields[key]) {
            null, Null -> null
            is IntNum -> v.value
            is FloatNum -> {
                if (!v.value.isFinite()) throw VaultJsonException("non-finite number for $key")
                v.value.toLong()
            }
            else -> throw VaultJsonException("expected number for $key")
        }

        fun optionalExactLong(key: String): Long? = when (val v = fields[key]) {
            null, Null -> null
            else -> exactLongValue(v, key)
        }

        fun requiredExactLong(key: String): Long {
            val v = fields[key] ?: throw VaultJsonException("missing $key")
            return exactLongValue(v, key)
        }

        private fun exactLongValue(v: VaultJsonValue, key: String): Long = when (v) {
            is IntNum -> v.value
            is FloatNum -> {
                val d = v.value
                if (!d.isFinite() ||
                    d < Long.MIN_VALUE.toDouble() ||
                    d >= Long.MAX_VALUE.toDouble()
                ) {
                    throw VaultJsonException("out-of-range integer for $key")
                }
                val converted = d.toLong()
                if (converted.toDouble() != d) {
                    throw VaultJsonException("non-integer number for $key")
                }
                converted
            }
            else -> throw VaultJsonException("expected integer for $key")
        }
    }
}

internal object VaultJson {
    private const val MAX_DEPTH = 64

    fun parse(source: String): VaultJsonValue {
        val parser = Parser(source)
        val value = parser.parseValue(0)
        parser.skipWhitespace()
        if (!parser.isAtEnd()) {
            throw VaultJsonException("trailing characters after JSON value")
        }
        return value
    }

    private class Parser(private val s: String) {
        private var pos = 0

        fun isAtEnd(): Boolean = pos >= s.length

        fun skipWhitespace() {
            while (pos < s.length) {
                when (s[pos]) {
                    ' ', '\t', '\n', '\r' -> pos++
                    else -> return
                }
            }
        }

        fun parseValue(depth: Int): VaultJsonValue {
            if (depth > MAX_DEPTH) throw VaultJsonException("JSON nesting too deep")
            skipWhitespace()
            if (pos >= s.length) throw VaultJsonException("unexpected end of JSON")
            return when (val ch = s[pos]) {
                '{' -> parseObject(depth + 1)
                '[' -> parseArray(depth + 1)
                '"' -> VaultJsonValue.Str(parseString())
                't' -> {
                    expectLiteral("true")
                    VaultJsonValue.Bool(true)
                }
                'f' -> {
                    expectLiteral("false")
                    VaultJsonValue.Bool(false)
                }
                'n' -> {
                    expectLiteral("null")
                    VaultJsonValue.Null
                }
                '-', in '0'..'9' -> parseNumber()
                else -> throw VaultJsonException("unexpected token '$ch'")
            }
        }

        private fun parseObject(depth: Int): VaultJsonValue.Obj {
            pos++ // '{'
            skipWhitespace()
            val map = LinkedHashMap<String, VaultJsonValue>()
            if (pos < s.length && s[pos] == '}') {
                pos++
                return VaultJsonValue.Obj(map)
            }
            while (true) {
                skipWhitespace()
                if (pos >= s.length || s[pos] != '"') {
                    throw VaultJsonException("expected object key")
                }
                val key = parseString()
                skipWhitespace()
                if (pos >= s.length || s[pos] != ':') {
                    throw VaultJsonException("expected ':' after object key")
                }
                pos++
                map[key] = parseValue(depth)
                skipWhitespace()
                if (pos >= s.length) throw VaultJsonException("unterminated object")
                when (s[pos]) {
                    ',' -> pos++
                    '}' -> {
                        pos++
                        return VaultJsonValue.Obj(map)
                    }
                    else -> throw VaultJsonException("expected ',' or '}' in object")
                }
            }
        }

        private fun parseArray(depth: Int): VaultJsonValue.Arr {
            pos++ // '['
            skipWhitespace()
            val list = ArrayList<VaultJsonValue>()
            if (pos < s.length && s[pos] == ']') {
                pos++
                return VaultJsonValue.Arr(list)
            }
            while (true) {
                list.add(parseValue(depth))
                skipWhitespace()
                if (pos >= s.length) throw VaultJsonException("unterminated array")
                when (s[pos]) {
                    ',' -> pos++
                    ']' -> {
                        pos++
                        return VaultJsonValue.Arr(list)
                    }
                    else -> throw VaultJsonException("expected ',' or ']' in array")
                }
            }
        }

        private fun parseString(): String {
            pos++ // opening '"'
            val out = StringBuilder()
            while (pos < s.length) {
                val ch = s[pos++]
                if (ch == '"') return out.toString()
                if (ch.code < 0x20) {
                    throw VaultJsonException("unescaped control character in string")
                }
                if (ch != '\\') {
                    out.append(ch)
                    continue
                }
                if (pos >= s.length) throw VaultJsonException("unterminated escape")
                when (val esc = s[pos++]) {
                    '"', '\\', '/' -> out.append(esc)
                    'b' -> out.append('\b')
                    'f' -> out.append('\u000c')
                    'n' -> out.append('\n')
                    'r' -> out.append('\r')
                    't' -> out.append('\t')
                    'u' -> {
                        if (pos + 4 > s.length) {
                            throw VaultJsonException("truncated unicode escape")
                        }
                        var codeUnit = 0
                        repeat(4) {
                            val digit = hexValue(s[pos++])
                            if (digit < 0) throw VaultJsonException("invalid unicode escape")
                            codeUnit = (codeUnit shl 4) or digit
                        }
                        out.append(codeUnit.toChar())
                    }
                    else -> throw VaultJsonException("invalid escape '\\$esc'")
                }
            }
            throw VaultJsonException("unterminated string")
        }

        private fun parseNumber(): VaultJsonValue {
            val start = pos
            if (s[pos] == '-') {
                pos++
                if (pos >= s.length) throw VaultJsonException("invalid number")
            }
            if (s[pos] == '0') {
                pos++
                if (pos < s.length && s[pos] in '0'..'9') {
                    throw VaultJsonException("leading zero in number")
                }
            } else if (s[pos] in '1'..'9') {
                while (pos < s.length && s[pos] in '0'..'9') pos++
            } else {
                throw VaultJsonException("invalid number")
            }

            var isFloat = false
            if (pos < s.length && s[pos] == '.') {
                isFloat = true
                pos++
                if (pos >= s.length || s[pos] !in '0'..'9') {
                    throw VaultJsonException("invalid fraction in number")
                }
                while (pos < s.length && s[pos] in '0'..'9') pos++
            }
            if (pos < s.length && (s[pos] == 'e' || s[pos] == 'E')) {
                isFloat = true
                pos++
                if (pos < s.length && (s[pos] == '+' || s[pos] == '-')) pos++
                if (pos >= s.length || s[pos] !in '0'..'9') {
                    throw VaultJsonException("invalid exponent in number")
                }
                while (pos < s.length && s[pos] in '0'..'9') pos++
            }

            val token = s.substring(start, pos)
            if (!isFloat) {
                token.toLongOrNull()?.let { return VaultJsonValue.IntNum(it) }
            }
            val parsed = token.toDoubleOrNull()
            if (parsed == null || !parsed.isFinite()) {
                throw VaultJsonException("non-finite number")
            }
            return VaultJsonValue.FloatNum(parsed)
        }

        private fun expectLiteral(literal: String) {
            if (!s.startsWith(literal, pos)) {
                throw VaultJsonException("expected '$literal'")
            }
            pos += literal.length
        }

        private fun hexValue(ch: Char): Int = when (ch) {
            in '0'..'9' -> ch - '0'
            in 'a'..'f' -> ch - 'a' + 10
            in 'A'..'F' -> ch - 'A' + 10
            else -> -1
        }
    }
}
