// cspell:ignore assetlinks
package org.autobutler.vault

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.URI
import javax.net.ssl.HttpsURLConnection

/**
 * Direct Digital Asset Links verification for native Android apps (#3601).
 *
 * Privacy and security guarantees:
 * - NEVER calls Google's Digital Asset Links API or any third-party lookup
 *   service. No package name or domain is ever sent to a third party.
 * - Derives candidate domains only by intersecting the installed app's local
 *   `asset_statements` manifest metadata and reverse-DNS package tokens with
 *   domains already present in the user's decrypted vault entries.
 * - Verifies each candidate domain directly over HTTPS at
 *   `https://<domain>/.well-known/assetlinks.json` with redirects disabled
 *   (`instanceFollowRedirects = false`), short timeouts, a strict response
 *   size cap, and zero package name or user information in the request.
 * - Accepts a statement only when `target.namespace == "android_app"`,
 *   `target.package_name == packageName`, the relation grants credential or
 *   URL handling (`delegate_permission/common.get_login_creds` or
 *   `delegate_permission/common.handle_all_urls`), and
 *   `target.sha256_cert_fingerprints` matches the installed APK's verified
 *   single-signer SHA-256 digest.
 * - Caches verification results in `noBackupFilesDir/vault-autofill/assetlinks-cache.json`
 *   keyed by `(domain, packageName, signerDigest)` so repeat fills work
 *   offline and the cache is wiped automatically on sign-out or reset.
 */
object VaultAutofillDigitalAssetLinks {
    private const val CACHE_FILE_NAME = "assetlinks-cache.json"
    private const val CACHE_SCHEMA = 1
    private const val MAX_CACHE_ENTRIES = 128
    private const val MAX_CANDIDATE_DOMAINS = 4
    private const val CONNECT_TIMEOUT_MILLIS = 3_000
    private const val READ_TIMEOUT_MILLIS = 3_000
    private const val MAX_RESPONSE_BYTES = 256 * 1024

    /** Positive DAL verification cache TTL (24 hours). */
    const val POSITIVE_TTL_MILLIS = 24L * 60L * 60L * 1000L

    /** Negative DAL verification cache TTL (1 hour). */
    const val NEGATIVE_TTL_MILLIS = 60L * 60L * 1000L

    private val ALLOWED_RELATIONS = setOf(
        "delegate_permission/common.get_login_creds",
        "delegate_permission/common.handle_all_urls",
    )

    // Common two-label public suffixes that must never be treated as a
    // standalone registrable domain when deriving parent or reverse-DNS hosts.
    private val TWO_LABEL_PUBLIC_SUFFIXES = setOf(
        "ac.uk",
        "co.in",
        "co.jp",
        "co.kr",
        "co.nz",
        "co.uk",
        "co.za",
        "com.au",
        "com.br",
        "com.cn",
        "com.hk",
        "com.mx",
        "com.sg",
        "com.tr",
        "com.tw",
        "edu.au",
        "gov.au",
        "gov.uk",
        "net.au",
        "org.au",
        "org.uk",
    )

    private val HOST_PATTERN = Regex("^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$")
    private val IPV4_PATTERN = Regex("^\\d{1,3}(?:\\.\\d{1,3}){3}$")
    private val cacheLock = Any()

    private data class CacheEntry(
        val verified: Boolean,
        val expiresAtEpochMillis: Long,
    )

    /**
     * Extracts candidate web domains for [packageName] that ALSO appear in
     * [items] (the user's decrypted vault entries), combining local
     * `asset_statements` metadata from `PackageManager` and reverse-DNS
     * package tokens. Never makes network calls and never trusts any candidate
     * without verifying `/.well-known/assetlinks.json`.
     */
    fun extractCandidateDomains(
        context: Context,
        packageName: String,
        items: List<VaultOpenedItem>,
    ): List<String> {
        val vaultHosts = LinkedHashSet<String>()
        val vaultBaseDomains = LinkedHashSet<String>()
        for (opened in items) {
            if (opened.data.kind != VaultItemKind.ENTRY) continue
            if (opened.data.matchMode == VaultMatchMode.NEVER) continue
            val host = VaultHosts.hostOf(opened.data.url)
            if (!isVerifiableHost(host)) continue
            vaultHosts.add(host)
            parentDomainOf(host)?.let { vaultBaseDomains.add(it) }
        }
        if (vaultHosts.isEmpty()) return emptyList()

        val appDeclaredHosts = readAppAssetStatementHosts(context, packageName)
        val reverseCandidates = reverseDnsCandidates(packageName)

        val candidates = LinkedHashSet<String>()
        fun addIfMatchesVault(host: String) {
            if (candidates.size >= MAX_CANDIDATE_DOMAINS) return
            if (!isVerifiableHost(host)) return
            val directMatch = host in vaultHosts ||
                host in vaultBaseDomains ||
                vaultHosts.any { it.endsWith(".$host") || host.endsWith(".$it") }
            if (directMatch) {
                candidates.add(host)
            }
        }

        for (declared in appDeclaredHosts) {
            addIfMatchesVault(declared)
            parentDomainOf(declared)?.let { addIfMatchesVault(it) }
        }
        for (reversed in reverseCandidates) {
            addIfMatchesVault(reversed)
        }
        // Also check exact vault hosts whose registrable domain matches a
        // reverse-DNS candidate (e.g. vault has `www.example.com` or
        // `login.example.com` and package is `com.example.bank`).
        for (vaultHost in vaultHosts) {
            if (candidates.size >= MAX_CANDIDATE_DOMAINS) break
            if (reverseCandidates.any { vaultHost == it || vaultHost.endsWith(".$it") }) {
                candidates.add(vaultHost)
            }
        }
        return candidates.toList()
    }

    /**
     * Returns candidate domains already positively cached on disk for
     * ([packageName], [signerDigestHex]) at [nowEpochMillis]. Synchronous,
     * zero network calls.
     */
    fun cachedVerifiedDomains(
        context: Context,
        packageName: String,
        signerDigestHex: String,
        candidateDomains: List<String>,
        nowEpochMillis: Long = System.currentTimeMillis(),
    ): List<String> {
        val normalizedDigest = VaultAutofillAppMatcher.normalizeSha256Hex(signerDigestHex)
            ?: return emptyList()
        if (candidateDomains.isEmpty()) return emptyList()
        synchronized(cacheLock) {
            val cache = readCacheLocked(cacheFile(context), nowEpochMillis)
            return candidateDomains.filter { host ->
                cache[cacheKey(host, packageName, normalizedDigest)]?.verified == true
            }
        }
    }

    /**
     * Returns candidate domains that have no unexpired cache entry (positive or
     * negative) for ([packageName], [signerDigestHex]) at [nowEpochMillis].
     */
    fun uncachedCandidates(
        context: Context,
        packageName: String,
        signerDigestHex: String,
        candidateDomains: List<String>,
        nowEpochMillis: Long = System.currentTimeMillis(),
    ): List<String> {
        val normalizedDigest = VaultAutofillAppMatcher.normalizeSha256Hex(signerDigestHex)
            ?: return emptyList()
        if (candidateDomains.isEmpty()) return emptyList()
        synchronized(cacheLock) {
            val cache = readCacheLocked(cacheFile(context), nowEpochMillis)
            return candidateDomains.filter { host ->
                isVerifiableHost(host) &&
                    cache[cacheKey(host, packageName, normalizedDigest)] == null
            }
        }
    }

    /**
     * Verifies [candidateDomains] for ([packageName], [signerDigestHex]) using
     * the disk cache first and fetching `https://<domain>/.well-known/assetlinks.json`
     * directly over HTTPS for cache misses. Must be called off the main thread.
     */
    fun verifyCandidates(
        context: Context,
        packageName: String,
        signerDigestHex: String,
        candidateDomains: List<String>,
        nowEpochMillis: Long = System.currentTimeMillis(),
    ): List<String> {
        val normalizedDigest = VaultAutofillAppMatcher.normalizeSha256Hex(signerDigestHex)
            ?: return emptyList()
        if (packageName.isBlank() || candidateDomains.isEmpty()) return emptyList()

        val verified = ArrayList<String>()
        val cacheSnapshot: MutableMap<String, CacheEntry>
        synchronized(cacheLock) {
            cacheSnapshot = readCacheLocked(cacheFile(context), nowEpochMillis).toMutableMap()
        }

        var cacheChanged = false
        for (host in candidateDomains.take(MAX_CANDIDATE_DOMAINS)) {
            if (!isVerifiableHost(host)) continue
            val key = cacheKey(host, packageName, normalizedDigest)
            val cached = cacheSnapshot[key]
            if (cached != null && cached.expiresAtEpochMillis > nowEpochMillis) {
                if (cached.verified) verified.add(host)
                continue
            }

            val rawJson = fetchAssetLinksJson(host)
            if (rawJson != null) {
                val ok = verifyAssetLinksJson(rawJson, packageName, normalizedDigest)
                val ttl = if (ok) POSITIVE_TTL_MILLIS else NEGATIVE_TTL_MILLIS
                cacheSnapshot[key] = CacheEntry(
                    verified = ok,
                    expiresAtEpochMillis = nowEpochMillis + ttl,
                )
                cacheChanged = true
                if (ok) verified.add(host)
            }
            // Transient network failure (`rawJson == null`) is intentionally
            // not negatively cached so the user can retry once online.
        }

        if (cacheChanged) {
            synchronized(cacheLock) {
                writeCacheLocked(cacheFile(context), cacheSnapshot, nowEpochMillis)
            }
        }
        return verified
    }

    /**
     * Parses a website's `/.well-known/assetlinks.json` body and verifies that
     * at least one statement grants login/URL access to [packageName] signed
     * by [signerDigestHex]. Fails closed on malformed JSON or missing fields.
     */
    fun verifyAssetLinksJson(
        rawJson: String,
        packageName: String,
        signerDigestHex: String,
    ): Boolean {
        val pkg = packageName.trim()
        if (pkg.isEmpty()) return false
        val normalizedDigest = VaultAutofillAppMatcher.normalizeSha256Hex(signerDigestHex)
            ?: return false
        return try {
            val statements = JSONArray(rawJson)
            for (i in 0 until statements.length()) {
                val statement = statements.optJSONObject(i) ?: continue
                val relations = statement.optJSONArray("relation") ?: continue
                var hasAllowedRelation = false
                for (r in 0 until relations.length()) {
                    val relation = (relations.opt(r) as? String)?.trim()
                    if (relation != null && relation in ALLOWED_RELATIONS) {
                        hasAllowedRelation = true
                        break
                    }
                }
                if (!hasAllowedRelation) continue

                val target = statement.optJSONObject("target") ?: continue
                if (target.optString("namespace", "") != "android_app") continue
                if (target.optString("package_name", "") != pkg) continue

                val rawFingerprints = target.optJSONArray("sha256_cert_fingerprints") ?: continue
                val fingerprints = ArrayList<String>(rawFingerprints.length())
                for (f in 0 until rawFingerprints.length()) {
                    val fp = (rawFingerprints.opt(f) as? String)?.trim()
                    if (!fp.isNullOrEmpty()) fingerprints.add(fp)
                }
                if (VaultAutofillAppMatcher.matchesFingerprintList(fingerprints, normalizedDigest)) {
                    return true
                }
            }
            false
        } catch (_: JSONException) {
            false
        }
    }

    /**
     * Parses an installed app's `asset_statements` JSON string and returns
     * normalized `https://` web hosts it claims. Claims are never trusted on
     * their own — only used as candidates for bidirectional verification.
     */
    fun parseAssetStatementsHosts(rawJson: String): List<String> {
        return try {
            val statements = JSONArray(rawJson)
            val hosts = LinkedHashSet<String>()
            for (i in 0 until statements.length()) {
                val obj = statements.optJSONObject(i) ?: continue
                val includeUrl = obj.optString("include", "").trim()
                if (includeUrl.startsWith("https://", ignoreCase = true)) {
                    val host = VaultHosts.hostOf(includeUrl)
                    if (isVerifiableHost(host)) hosts.add(host)
                }
                val target = obj.optJSONObject("target") ?: continue
                if (target.optString("namespace", "") == "web") {
                    val site = target.optString("site", "").trim()
                    if (site.startsWith("https://", ignoreCase = true)) {
                        val host = VaultHosts.hostOf(site)
                        if (isVerifiableHost(host)) hosts.add(host)
                    }
                }
            }
            hosts.toList()
        } catch (_: JSONException) {
            emptyList()
        }
    }

    /**
     * Derives safe reverse-DNS candidate domains from [packageName] (e.g.
     * `com.example.bank` -> `bank.example.com`, `example.com`).
     */
    fun reverseDnsCandidates(packageName: String): List<String> {
        val parts = packageName.trim().lowercase()
            .split('.')
            .filter { it.isNotEmpty() }
        if (parts.size < 2) return emptyList()

        val candidates = LinkedHashSet<String>()
        val reversed = parts.reversed()
        val full = reversed.joinToString(".")
        if (isVerifiableHost(full)) candidates.add(full)

        val twoLabel = "${parts[1]}.${parts[0]}"
        if (isVerifiableHost(twoLabel)) candidates.add(twoLabel)

        if (parts.size >= 3) {
            val threeLabel = "${parts[2]}.${parts[1]}.${parts[0]}"
            if (isVerifiableHost(threeLabel)) candidates.add(threeLabel)
        }
        return candidates.toList()
    }

    /**
     * Whether [host] is a valid public-looking DNS hostname suitable for direct
     * HTTPS `/.well-known/assetlinks.json` verification (rejects IP literals,
     * `localhost`, single-label names, and bare two-label public suffixes).
     */
    fun isVerifiableHost(host: String): Boolean {
        val clean = host.trim().lowercase()
        if (clean.isEmpty() || clean.length > 253) return false
        if (clean == "localhost" || clean.endsWith(".localhost")) return false
        if (':' in clean || IPV4_PATTERN.matches(clean)) return false
        if (!HOST_PATTERN.matches(clean)) return false
        if (clean in TWO_LABEL_PUBLIC_SUFFIXES) return false
        return true
    }

    private fun parentDomainOf(host: String): String? {
        val parts = host.split('.')
        if (parts.size < 3) return null
        val lastTwo = "${parts[parts.size - 2]}.${parts[parts.size - 1]}"
        val parent = if (lastTwo in TWO_LABEL_PUBLIC_SUFFIXES) {
            if (parts.size < 4) return null
            "${parts[parts.size - 3]}.$lastTwo"
        } else {
            lastTwo
        }
        return parent.takeIf { isVerifiableHost(it) && it != host }
    }

    private fun readAppAssetStatementHosts(context: Context, packageName: String): List<String> {
        val pm = context.packageManager
        return try {
            val appInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getApplicationInfo(
                    packageName,
                    PackageManager.ApplicationInfoFlags.of(PackageManager.GET_META_DATA.toLong()),
                )
            } else {
                @Suppress("DEPRECATION")
                pm.getApplicationInfo(packageName, PackageManager.GET_META_DATA)
            }
            val metaData = appInfo.metaData ?: return emptyList()
            val resId = metaData.getInt("asset_statements", 0)
            val raw = if (resId != 0) {
                pm.getResourcesForApplication(appInfo).getString(resId)
            } else {
                metaData.getString("asset_statements")
            } ?: return emptyList()
            parseAssetStatementsHosts(raw)
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun fetchAssetLinksJson(host: String): String? {
        if (!isVerifiableHost(host)) return null
        var connection: HttpsURLConnection? = null
        return try {
            val url = URI("https", host, "/.well-known/assetlinks.json", null).toURL()
            connection = (url.openConnection() as? HttpsURLConnection) ?: return null
            connection.requestMethod = "GET"
            // Digital Asset Links spec forbids redirects on assetlinks.json.
            connection.instanceFollowRedirects = false
            connection.connectTimeout = CONNECT_TIMEOUT_MILLIS
            connection.readTimeout = READ_TIMEOUT_MILLIS
            connection.useCaches = false
            connection.setRequestProperty("Accept", "application/json")

            if (connection.responseCode != HttpsURLConnection.HTTP_OK) {
                return null
            }
            connection.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(4096)
                var total = 0
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > MAX_RESPONSE_BYTES) return null
                    out.write(buffer, 0, read)
                }
                out.toString(Charsets.UTF_8.name())
            }
        } catch (_: Exception) {
            null
        } finally {
            connection?.disconnect()
        }
    }

    private fun cacheFile(context: Context): File =
        File(VaultAutofillReader.cacheDirectory(context), CACHE_FILE_NAME)

    private fun cacheKey(host: String, packageName: String, normalizedDigest: String): String =
        "${host.lowercase()}|$packageName|$normalizedDigest"

    private fun readCacheLocked(file: File, nowEpochMillis: Long): Map<String, CacheEntry> {
        if (!file.isFile) return emptyMap()
        val raw = try {
            file.readText(Charsets.UTF_8)
        } catch (_: IOException) {
            return emptyMap()
        }
        return try {
            val root = JSONObject(raw)
            if (root.optInt("schema", -1) != CACHE_SCHEMA) return emptyMap()
            val entries = root.optJSONObject("entries") ?: return emptyMap()
            val out = LinkedHashMap<String, CacheEntry>()
            val keys = entries.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                val obj = entries.optJSONObject(key) ?: continue
                val expiresAt = obj.optLong("expiresAtEpochMillis", 0L)
                if (expiresAt <= nowEpochMillis) continue
                out[key] = CacheEntry(
                    verified = obj.optBoolean("verified", false),
                    expiresAtEpochMillis = expiresAt,
                )
            }
            out
        } catch (_: JSONException) {
            emptyMap()
        }
    }

    private fun writeCacheLocked(
        file: File,
        entries: Map<String, CacheEntry>,
        nowEpochMillis: Long,
    ) {
        val parent = file.parentFile ?: return
        if (!parent.exists() && !parent.mkdirs()) return
        val live = entries.entries
            .filter { it.value.expiresAtEpochMillis > nowEpochMillis }
            .sortedByDescending { it.value.expiresAtEpochMillis }
            .take(MAX_CACHE_ENTRIES)
        val entriesObj = JSONObject()
        for ((key, value) in live) {
            entriesObj.put(
                key,
                JSONObject()
                    .put("verified", value.verified)
                    .put("expiresAtEpochMillis", value.expiresAtEpochMillis),
            )
        }
        val payload = JSONObject()
            .put("schema", CACHE_SCHEMA)
            .put("entries", entriesObj)
            .toString()
        val temp = File(parent, "$CACHE_FILE_NAME.tmp")
        try {
            temp.writeText(payload, Charsets.UTF_8)
            if (!temp.renameTo(file)) {
                file.writeText(payload, Charsets.UTF_8)
                temp.delete()
            }
        } catch (_: IOException) {
            temp.delete()
        }
    }
}
