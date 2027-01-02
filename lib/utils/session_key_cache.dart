import 'package:quark/utils/session_key_cache_io.dart'
    if (dart.library.js_interop) 'package:quark/utils/session_key_cache_web.dart'
    as platform;

/// Normalizes a Quark host address so `https://Quark.local/` and
/// `https://quark.local` share one session-key cache slot while preserving the
/// same-origin web root `'/'`.
String normalizeSessionKeyHost(String host) {
  final trimmed = host.trim().toLowerCase();
  final withoutTrailingSlashes = trimmed.replaceAll(RegExp(r'/+$'), '');
  return withoutTrailingSlashes.isEmpty ? trimmed : withoutTrailingSlashes;
}

/// Cache key holding the signed-in account's unwrapped chat identity seeds on
/// [host].
String chatSessionCacheKey(String host) =>
    'chat_identity:${normalizeSessionKeyHost(host)}';

/// Pre-normalization cache key written before #6119 when [host] carried uppercase
/// letters or trailing slashes.
String _legacyChatSessionCacheKey(String host) => 'chat_identity:$host';

/// Cache key holding the signed-in account's unwrapped vault key payload on
/// [host].
String vaultSessionCacheKey(String host) =>
    'vault_key:${normalizeSessionKeyHost(host)}';

/// Reads [key] from the platform's session-scoped key store: the OS secure
/// keystore on native, and WebCrypto-wrapped IndexedDB on the web (#6119).
Future<String?> readSessionKeyCache(String key) => platform.read(key);

/// Stores [value] under [key] in the platform's session-scoped key store.
Future<void> writeSessionKeyCache(String key, String value) =>
    platform.write(key, value);

/// Deletes [key] from the platform's session-scoped key store.
Future<void> deleteSessionKeyCache(String key) => platform.delete(key);

/// Reads the cached chat identity seeds for [host], falling back to a
/// pre-#6119 un-normalized host key when present.
Future<String?> readChatSessionKey(String host) async {
  final canonical = chatSessionCacheKey(host);
  final value = await readSessionKeyCache(canonical);
  if (value != null) return value;
  final legacy = _legacyChatSessionCacheKey(host);
  if (legacy == canonical) return null;
  return readSessionKeyCache(legacy);
}

/// Deletes every cached chat and vault session key recorded for [host].
Future<void> forgetSessionKeysForHost(String? host) async {
  if (host == null || host.trim().isEmpty) return;
  final canonicalChat = chatSessionCacheKey(host);
  final legacyChat = _legacyChatSessionCacheKey(host);
  await Future.wait([
    deleteSessionKeyCache(canonicalChat),
    if (legacyChat != canonicalChat) deleteSessionKeyCache(legacyChat),
    deleteSessionKeyCache(vaultSessionCacheKey(host)),
  ]);
}
