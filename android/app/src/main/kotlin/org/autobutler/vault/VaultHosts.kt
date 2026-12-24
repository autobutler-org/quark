package org.autobutler.vault

/**
 * Host extraction and domain matching pinned to `VaultItemData.hostOf`
 * (`lib/models/vault_item.dart`) by `test/testdata/vault_autofill_vectors.json`
 * (#3597).
 *
 * Follows Dart's `Uri.tryParse` rules rather than `java.net.URI`: backslashes
 * end the authority, user info ends at the first `@`, escapes of unreserved
 * characters are decoded, disallowed host characters produce an empty host,
 * and ports follow Dart's `int.tryParse` syntax.
 */
object VaultHosts {
    private const val SUB_DELIMS = "!$&'()*+,;="
    private val PORT_PATTERN = Regex("[+-]?([0-9]+|0[xX][0-9a-fA-F]+)")

    /**
     * Returns the lowercased host of [url] (reading a scheme-less URL as
     * `https`), or `""` when none can be parsed.
     */
    fun hostOf(url: String): String {
        val trimmed = url.trim()
        if (trimmed.isEmpty()) return ""
        val normalized = (if (trimmed.contains("://")) trimmed else "https://$trimmed")
            .replace('\\', '/')

        val schemeEnd = normalized.indexOfFirst { it in ":/?#" }
        val rest = if (schemeEnd > 0 && normalized[schemeEnd] == ':') {
            if (!isScheme(normalized.substring(0, schemeEnd))) return ""
            normalized.substring(schemeEnd + 1)
        } else {
            normalized
        }
        if (!rest.startsWith("//")) return ""
        var authority = rest.drop(2).takeWhile { it !in "/?#" }

        val at = authority.indexOf('@')
        if (at >= 0) {
            val userInfo = authority.substring(0, at)
            if ('[' in userInfo || ']' in userInfo) return ""
            authority = authority.substring(at + 1)
        }

        val host: String
        val port: String
        if (authority.startsWith('[')) {
            val close = authority.indexOf(']')
            if (close < 0) return ""
            host = authority.substring(1, close)
            val after = authority.substring(close + 1)
            if (after.isNotEmpty() && !after.startsWith(':')) return ""
            port = after.drop(1)
            if (!isIpv6(host)) return ""
        } else {
            val colon = authority.indexOf(':')
            val rawHost = if (colon < 0) authority else authority.substring(0, colon)
            host = decodeRegName(rawHost) ?: return ""
            port = if (colon < 0) "" else authority.substring(colon + 1)
        }
        if (port.isNotEmpty() && !PORT_PATTERN.matches(port.trim())) return ""
        return host.lowercase()
    }

    /**
     * Whether an entry saved for [site] matches [url]: exact host match or
     * [site]'s host is a parent domain of [url]'s host.
     */
    fun matches(url: String, site: String): Boolean {
        val host = hostOf(url)
        val siteHost = hostOf(site)
        return host.isNotEmpty() &&
            siteHost.isNotEmpty() &&
            (host == siteHost || host.endsWith(".$siteHost"))
    }

    /**
     * Whether a decrypted vault [item] should be offered for [url], respecting
     * its [VaultItemData.kind] and [VaultItemData.matchMode].
     */
    fun matches(url: String, item: VaultItemData): Boolean {
        if (item.kind != VaultItemKind.ENTRY) return false
        return when (item.matchMode) {
            VaultMatchMode.NEVER -> false
            VaultMatchMode.HOST -> {
                val host = hostOf(url)
                val siteHost = hostOf(item.url)
                host.isNotEmpty() && host == siteHost
            }
            VaultMatchMode.BASE_DOMAIN,
            VaultMatchMode.ORIGIN,
            VaultMatchMode.STARTS_WITH,
            -> matches(url, item.url)
        }
    }

    private fun isScheme(scheme: String): Boolean =
        scheme[0].isAsciiLetter() &&
            scheme.all { it.isAsciiLetter() || it in '0'..'9' || it in "+-." }

    private fun decodeRegName(name: String): String? {
        val out = StringBuilder(name.length)
        var i = 0
        while (i < name.length) {
            val ch = name[i]
            if (ch == '%' && i + 2 < name.length && name[i + 1].isHex() && name[i + 2].isHex()) {
                val decoded = name.substring(i + 1, i + 3).toInt(16).toChar()
                if (decoded.isUnreserved()) {
                    out.append(decoded)
                    i += 3
                    continue
                }
            }
            if (!ch.isUnreserved() && ch !in SUB_DELIMS) return null
            out.append(ch)
            i++
        }
        return out.toString()
    }

    private fun isIpv6(host: String): Boolean {
        val doubleColon = host.indexOf("::")
        if (doubleColon < 0) return ipv6Groups(host) == 8
        if (host.indexOf("::", doubleColon + 1) >= 0) return false
        val left = host.substring(0, doubleColon)
        if ('.' in left) return false
        val leftCount = ipv6Groups(left) ?: return false
        val rightCount = ipv6Groups(host.substring(doubleColon + 2)) ?: return false
        return leftCount + rightCount <= 7
    }

    private fun ipv6Groups(part: String): Int? {
        if (part.isEmpty()) return 0
        val groups = part.split(':')
        var count = 0
        for ((index, group) in groups.withIndex()) {
            count += if (index == groups.lastIndex && '.' in group) {
                val quad = group.split('.')
                val valid = quad.size == 4 && quad.all { octet ->
                    val significant = octet.trimStart('0')
                    octet.isNotEmpty() &&
                        octet.all { it in '0'..'9' } &&
                        significant.length <= 3 &&
                        (significant.ifEmpty { "0" }.toInt() <= 255)
                }
                if (!valid) return null
                2
            } else if (group.length in 1..4 && group.all { it.isHex() }) {
                1
            } else {
                return null
            }
        }
        return count
    }

    private fun Char.isAsciiLetter(): Boolean = this in 'a'..'z' || this in 'A'..'Z'

    private fun Char.isHex(): Boolean = this in '0'..'9' || this in 'a'..'f' || this in 'A'..'F'

    private fun Char.isUnreserved(): Boolean = isAsciiLetter() || this in '0'..'9' || this in "-._~"
}
