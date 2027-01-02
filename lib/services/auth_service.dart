import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/book_offline_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/push_notifications_controller.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/models/vault_key.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/book_offline_store.dart';
import 'package:quark/services/chat_collapsed_areas_store.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/feature_flags_service.dart';
import 'package:quark/services/identity_service.dart';
import 'package:quark/services/photo_disk_cache.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_quicktype.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/services/vault_service.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase.dart';
import 'package:quark/utils/session_key_cache.dart';
import 'package:sodium/sodium_sumo.dart' show SecureKey;

/// Result of a successful [AuthService.checkStatus] call.
class AuthStatus {
  /// Whether the quark has been set up with a local account.
  final bool setupComplete;

  /// The signed-in username, or null when the call carried no valid session.
  final String? username;

  /// Whether the signed-in user is an admin. False without a valid session.
  ///
  /// Only decides what the app shows; the Quark still refuses admin-only
  /// requests from anyone else.
  final bool isAdmin;

  /// The signed-in account's id, or null without a valid session.
  final int? userId;

  /// The signed-in account's profile picture version in Unix milliseconds,
  /// or null when it has none.
  final int? avatarUpdatedAt;

  /// Whether the Quark's sign-in page may offer to request an account (#1908).
  /// False before setup, and when the Quark does not say.
  final bool accessRequestsEnabled;

  /// Whether the signed-in account's recovery key came from a phrase shorter
  /// than [recoveryPhraseWords] words, or one of unknown length (#3183).
  /// False without a session, and from a Quark that does not say.
  final bool shortRecoveryPhrase;

  /// Grantable app ids the signed-in account can open (#4114), or null when
  /// omitted (before sign-in, or from a Quark older than #4116).
  final Set<String>? apps;

  /// Every app id the Quark can grant (#5325), or null before sign-in.
  final Set<String>? grantableApps;

  /// Chosen opening app id (#4120), or null for automatic (or unauthenticated).
  final String? landingApp;

  /// Whether the Quark's `/auth/status` payload included the `landingApp` field.
  final bool landingAppProvided;

  /// Ordered grantable app ids pinned to the top of the drawer (#4662).
  final List<String> pinnedApps;

  /// Whether the Quark's `/auth/status` payload included the `pinnedApps` field.
  final bool pinnedAppsProvided;

  static final Set<String> _allAppsSet = Set<String>.unmodifiable(AppId.all);

  /// Effective granted apps, treating null as every grantable app.
  Set<String> get effectiveApps => apps ?? _allAppsSet;

  const AuthStatus({
    required this.setupComplete,
    this.username,
    this.isAdmin = false,
    this.userId,
    this.avatarUpdatedAt,
    this.accessRequestsEnabled = false,
    this.shortRecoveryPhrase = false,
    this.apps,
    this.grantableApps,
    this.landingApp,
    this.landingAppProvided = false,
    this.pinnedApps = const [],
    this.pinnedAppsProvided = false,
  });
}

/// Result of [AuthService.setup] — shown once, must be surfaced to the user.
class SetupResult {
  final String sessionToken;

  /// Recovery phrase shown exactly once. Store it somewhere safe. The app
  /// generated it and sent the Quark only its recovery key (#2430).
  final String recoveryPhrase;

  const SetupResult({required this.sessionToken, required this.recoveryPhrase});
}

/// Result of [AuthService.login] and [AuthService.recover].
class LoginResult {
  final String sessionToken;

  /// The account the session is for.
  final String username;

  /// A recovery phrase to show the user once, from [AuthService.login]: the
  /// phrase the app just gave an account that had no recovery key, such as
  /// one an admin created (#1873, #2430). Non-null means the session has not
  /// been stored yet: the caller shows the phrase, then calls
  /// [AuthService.acceptSession] once it has been acknowledged.
  final String? recoveryPhrase;

  /// Whether recovery could not carry the account's vault forward because its
  /// vault key had no recovery-phrase wrap or did not open with the phrase
  /// (#3530).
  final bool vaultNotRecovered;

  const LoginResult({
    required this.sessionToken,
    required this.username,
    this.recoveryPhrase,
    this.vaultNotRecovered = false,
  });
}

/// Result of [AuthService.deleteAccount] and [AuthService.resetQuark].
class DeleteAccountResult {
  /// Whether stored files survived the call and are still on the Quark.
  ///
  /// The Quark decides this rather than the app deriving it from what it
  /// asked for: one place gets to say what counts as data left behind. True
  /// after an account-only deletion, which is the default path, so the person
  /// least expecting it is the one who meets it.
  final bool filesRetained;

  const DeleteAccountResult({required this.filesRetained});
}

/// Current TOTP two-factor authentication state for the signed-in account (#1341).
class TotpStatus {
  /// Whether TOTP two-factor authentication is enabled.
  final bool enabled;

  /// When TOTP was enabled, or null when disabled.
  final DateTime? enabledAt;

  const TotpStatus({required this.enabled, this.enabledAt});
}

/// One-time enrollment payload returned by [AuthService.setupTotp] (#1341).
class TotpSetupData {
  /// Unpadded Base32 secret for manual entry.
  final String secret;

  /// Standard `otpauth://totp/...` URI for QR code scanning.
  final String otpauthUri;

  /// Issuer label displayed by authenticator apps.
  final String issuer;

  /// Account label displayed by authenticator apps.
  final String accountName;

  const TotpSetupData({
    required this.secret,
    required this.otpauthUri,
    required this.issuer,
    required this.accountName,
  });
}

/// Thrown by [AuthService.login] when credentials succeeded and the account
/// requires a 6-digit TOTP authenticator code to finish sign-in (#1341).
class TotpRequiredException implements Exception {
  const TotpRequiredException();

  @override
  String toString() => 'TotpRequiredException';
}

/// How long an auth request may go unanswered before the Quark counts as
/// unreachable.
///
/// These all hit a local device over a LAN and return a few bytes, so anything
/// slower than this is a dead host, not a slow one. Bounds the whole request,
/// not just the connect phase, so a host that accepts the connection and then
/// goes silent still fails fast. [isQuarkUnreachableError] treats the resulting
/// [TimeoutException] as unreachable and routes to the disconnected UI.
const Duration kAuthRequestTimeout = Duration(seconds: 5);

/// The client every auth call goes out through. Overridable in tests.
///
/// Defaults to the session-wide [sharedHttpClient], so auth calls reuse the
/// connection the rest of the app is already holding open. Nothing here closes
/// the client it gets back.
@visibleForTesting
http.Client Function() authHttpClientFactory = () => sharedHttpClient;

/// The client a host probe goes out through, built for the host being probed
/// rather than the active one. Overridable in tests.
///
/// Its caller closes what this returns, so it may not hand back the shared
/// client.
@visibleForTesting
http.Client Function(String hostAddress) hostProbeHttpClientFactory =
    buildLocalTrustHttpClient;

/// The reachability check the host forms run before saving an address.
///
/// A `var` rather than a direct call so a widget test can answer for a Quark
/// that is not there, and so a test about something else can say yes without
/// standing a server up.
Future<bool> Function(String hostAddress) hostReachabilityProbe =
    AuthService.isReachable;

/// Whether an address that failed [hostReachabilityProbe] is a Quark too old
/// for this app (#5792). A `var` for the same reasons.
Future<bool> Function(String hostAddress) hostAgeProbe = AuthService.isTooOld;

/// Why none of [addresses] answered, for the user: [Errors.quarkTooOldForApp]
/// when one of them is a Quark too old for this app, else [otherwise].
Future<String> unreachableMessage(
  Iterable<String> addresses, {
  required String otherwise,
}) async => (await Future.wait(addresses.map(hostAgeProbe))).contains(true)
    ? Errors.quarkTooOldForApp
    : otherwise;

ChatKeysController _activeChatKeysController = ChatKeysController.instance;
VaultController _activeVaultController = VaultController.instance;
Future<AccountCrypto> Function() _loadAccountCrypto = AccountCrypto.load;
Future<ChatCrypto> Function() _loadChatCrypto = ChatCrypto.load;

Future<WrappedChatKeys?> _defaultChatKeysOnSignIn({
  required String password,
  SecureKey? phraseWrapKey,
  required String? sessionToken,
  Uint8List? authSalt,
}) => _activeChatKeysController.signedIn(
  password: password,
  phraseWrapKey: phraseWrapKey,
  sessionToken: sessionToken,
  authSalt: authSalt,
);

Future<WrappedVaultKey?> _defaultVaultKeysOnSignIn({
  required String password,
  AuthKeys? derivedKeys,
  AuthKeys? phraseKeys,
  required String? sessionToken,
  Uint8List? authSalt,
  String? username,
  bool deferPut = false,
  bool allowUnrecoverable = true,
}) => _activeVaultController.signedIn(
  password: password,
  derivedKeys: derivedKeys,
  phraseKeys: phraseKeys,
  sessionToken: sessionToken,
  authSalt: authSalt,
  username: username,
  deferPut: deferPut,
  allowUnrecoverable: allowUnrecoverable,
);

Future<WrappedChatKeys> _defaultChatKeysForRecovery({
  required String username,
  required String recoveryPhrase,
  AuthKeys? recoveryKeys,
  SecureKey? newPhraseWrapKey,
  required String newPassword,
  required Uint8List authSalt,
}) => _activeChatKeysController.keysForRecovery(
  username: username,
  recoveryPhrase: recoveryPhrase,
  recoveryKeys: recoveryKeys,
  newPhraseWrapKey: newPhraseWrapKey,
  newPassword: newPassword,
  authSalt: authSalt,
);

/// Binds custom [ChatKeysController], [VaultController], and crypto loaders
/// in unit tests so [AuthService] unlocks and counts derivations against the
/// test instances (#6119).
@visibleForTesting
void bindAuthKeyControllersForTest({
  ChatKeysController? chatKeys,
  VaultController? vault,
  Future<AccountCrypto> Function()? loadAccountCrypto,
  Future<ChatCrypto> Function()? loadChatCrypto,
}) {
  if (chatKeys != null) {
    _activeChatKeysController = chatKeys;
    chatKeysForRecovery = _defaultChatKeysForRecovery;
    chatKeysForPasswordChange = chatKeys.keysForPasswordChange;
    chatKeysForRecoveryPhraseWrap = chatKeys.keysForRecoveryPhraseWrap;
  }
  if (vault != null) {
    _activeVaultController = vault;
  }
  if (loadAccountCrypto != null) {
    _loadAccountCrypto = loadAccountCrypto;
  }
  if (loadChatCrypto != null) {
    _loadChatCrypto = loadChatCrypto;
    AuthSecret.loadCrypto = loadChatCrypto;
  }
}

/// Restores default [ChatKeysController], [VaultController], and crypto
/// loaders after [bindAuthKeyControllersForTest] (#6119).
@visibleForTesting
void resetAuthKeyControllersForTest() {
  _activeChatKeysController = ChatKeysController.instance;
  _activeVaultController = VaultController.instance;
  _loadAccountCrypto = AccountCrypto.load;
  _loadChatCrypto = ChatCrypto.load;
  AuthSecret.loadCrypto = ChatCrypto.load;
  chatKeysOnSignIn = _defaultChatKeysOnSignIn;
  vaultKeysOnSignIn = _defaultVaultKeysOnSignIn;
  chatKeysForRecovery = _defaultChatKeysForRecovery;
  chatKeysForPasswordChange = ChatKeysController.instance.keysForPasswordChange;
  chatKeysForRecoveryPhraseWrap =
      ChatKeysController.instance.keysForRecoveryPhraseWrap;
}

/// What a sign-in does with chat keys once it has the password (#2416):
/// unwrap them, or make them when the account has none. Overridable in tests.
///
/// [sessionToken] is the new session, which the app may not have stored yet,
/// or null for the stored one. [authSalt] is the salt the sign-in's auth key was derived with (#2430).
/// [phraseWrapKey] is the wrap key of a phrase the app generated, and the
/// result is the keys re-wrapped under it; see [ChatKeysController.signedIn].
Future<WrappedChatKeys?> Function({
  required String password,
  SecureKey? phraseWrapKey,
  required String? sessionToken,
  Uint8List? authSalt,
})
chatKeysOnSignIn = _defaultChatKeysOnSignIn;

/// What a sign-in does with the vault key once it has the password (#6119):
/// unwrap it, or make and store one when the account has none. Overridable in
/// tests.
Future<WrappedVaultKey?> Function({
  required String password,
  AuthKeys? derivedKeys,
  AuthKeys? phraseKeys,
  required String? sessionToken,
  Uint8List? authSalt,
  String? username,
  bool deferPut,
  bool allowUnrecoverable,
})
vaultKeysOnSignIn = _defaultVaultKeysOnSignIn;

/// Opens the account's chat keys with the recovery phrase and re-wraps them
/// under the new password, for [AuthService.recover] to send (#2416). See
/// [ChatKeysController.keysForRecovery]. Overridable in tests.
Future<WrappedChatKeys> Function({
  required String username,
  required String recoveryPhrase,
  AuthKeys? recoveryKeys,
  SecureKey? newPhraseWrapKey,
  required String newPassword,
  required Uint8List authSalt,
})
chatKeysForRecovery = _defaultChatKeysForRecovery;

/// Opens the account's chat keys with the current password and re-wraps them
/// under the new one, for [AuthService.changePassword] to send (#3022). See
/// [ChatKeysController.keysForPasswordChange]. Overridable in tests.
Future<WrappedChatKeys?> Function({
  required String currentPassword,
  required String newPassword,
  required Uint8List authSalt,
})
chatKeysForPasswordChange = ChatKeysController.instance.keysForPasswordChange;

/// Opens the account's chat keys with the current password and wraps them under
/// [phraseWrapKey] as well, for [AuthService.addRecoveryPhraseWrap] (#3530).
/// Overridable in tests.
Future<WrappedChatKeys?> Function({
  required String currentPassword,
  required SecureKey phraseWrapKey,
  required Uint8List authSalt,
})
chatKeysForRecoveryPhraseWrap =
    ChatKeysController.instance.keysForRecoveryPhraseWrap;

/// The signed-in account's wrapped vault key, or null when it has no vault,
/// for [AuthService.changePassword] and a recovery phrase rotation to
/// re-wrap (#3461). [sessionToken] is for a session the app has not stored
/// yet. Overridable in tests.
Future<WrappedVaultKey?> Function({String? sessionToken}) vaultKeyFetch =
    VaultService.fetchKey;

/// [username]'s wrapped vault key for a recovery, which has no session, or
/// null when the account has no vault (#3461). See
/// [AuthService.fetchRecoveryVaultKey]. Overridable in tests.
Future<WrappedVaultKey?> Function({
  required String username,
  String? recoveryPhrase,
  String? recoveryKey,
})
recoveryVaultKeyFetch = AuthService.fetchRecoveryVaultKey;

/// Opens the vault key [wrapped] with [keys]' `vaultWrapKey`, or null when it
/// does not open. Disposes [keys] unless [keep].
SecureKey? _openVaultKey(
  AccountCrypto crypto,
  WrappedSecret wrapped,
  AuthKeys keys, {
  bool keep = false,
}) {
  try {
    return crypto.unwrapVaultKey(
      wrapped,
      keys.vaultWrapKey,
      wrongSecret: 'the vault key does not open',
    );
  } on MessageException {
    return null;
  } finally {
    if (!keep) keys.dispose();
  }
}

/// [vaultKey] wrapped afresh at [KdfParams.standard]: under [password]'s
/// `vaultWrapKey` over [authSalt] (reusing [passwordKeys] when provided), and
/// under [phrase]'s when there is one.
WrappedVaultKey _wrapVaultKey(
  AccountCrypto crypto,
  SecureKey vaultKey, {
  required String password,
  AuthKeys? passwordKeys,
  required AuthKeys? phrase,
  required Uint8List authSalt,
}) {
  const params = KdfParams.standard;
  final keys =
      passwordKeys ?? crypto.deriveAuthKeys(password, authSalt, params);
  try {
    return WrappedVaultKey(
      byPassword: crypto.wrapVaultKey(vaultKey, keys.vaultWrapKey, authSalt),
      byPhrase: phrase == null
          ? null
          : crypto.wrapVaultKey(vaultKey, phrase.vaultWrapKey, authSalt),
      kdfParams: phrase == null ? params.split : params.phraseSplit,
    );
  } finally {
    if (passwordKeys == null) keys.dispose();
  }
}

/// The vault key re-wrapped for `PUT /auth/password` (#3461): opened with
/// [currentPassword] and wrapped under [newPassword] over [authSalt], the
/// phrase wrap kept as stored, since the phrase has not changed, and with it
/// the Argon2id cost it records, raised to [KdfParams.standard] where it is
/// below it (#3648). Null for an account with no vault, and for
/// one whose key [currentPassword] does not open, which then stays wrapped
/// under the password it was made with.
Future<WrappedVaultKey?> _vaultKeyForPasswordChange({
  required String currentPassword,
  required String newPassword,
  required Uint8List authSalt,
}) async {
  final stored = await vaultKeyFetch();
  if (stored == null) return null;
  final crypto = await _loadAccountCrypto();
  final params = stored.kdfParams;
  final vaultKey = _openVaultKey(
    crypto,
    stored.byPassword,
    crypto.deriveAuthKeys(currentPassword, stored.byPassword.salt, params),
  );
  if (vaultKey == null) return null;
  try {
    final next = params.atLeast(KdfParams.standard);
    final keys = crypto.deriveAuthKeys(newPassword, authSalt, next);
    try {
      return WrappedVaultKey(
        byPassword: crypto.wrapVaultKey(vaultKey, keys.vaultWrapKey, authSalt),
        byPhrase: stored.byPhrase,
        kdfParams: next,
      );
    } finally {
      keys.dispose();
    }
  } finally {
    vaultKey.dispose();
  }
}

/// The vault key re-wrapped for `POST /auth/recover` (#3461): fetched with
/// the same credential as the chat keys, opened with the phrase wrap, and
/// wrapped under [newPassword] and the phrase the account keeps
/// ([newPhraseKeys], else [recoveryKeys]).
///
/// [recoveryKeys] open the phrase wrap when given; without them, for an
/// account with no recovery key yet, the phrase derives its own. `key` is null
/// for an account with no vault (`notRecovered: false`), and for one whose
/// stored vault has no phrase wrap or does not open (`notRecovered: true`,
/// #3530): nothing the user still holds opens that vault, and there is no admin
/// recovery, so it stays under the lost password until it is deleted from the
/// vault page.
Future<({WrappedVaultKey? key, bool notRecovered})> _vaultKeyForRecovery({
  required String username,
  required String recoveryPhrase,
  required AuthKeys? recoveryKeys,
  required AuthKeys? newPhraseKeys,
  required String newPassword,
  AuthKeys? newPasswordKeys,
  required Uint8List authSalt,
}) async {
  final stored = await recoveryVaultKeyFetch(
    username: username,
    recoveryPhrase: recoveryKeys == null ? recoveryPhrase : null,
    recoveryKey: recoveryKeys?.authKey,
  );
  if (stored == null) return (key: null, notRecovered: false);
  final byPhrase = stored.byPhrase;
  if (byPhrase == null) return (key: null, notRecovered: true);
  final crypto = await _loadAccountCrypto();
  final vaultKey = _openVaultKey(
    crypto,
    byPhrase,
    recoveryKeys ??
        crypto.deriveRecoveryKeys(
          recoveryPhrase,
          byPhrase.salt,
          stored.kdfParams,
        ),
    keep: recoveryKeys != null,
  );
  if (vaultKey == null) return (key: null, notRecovered: true);
  try {
    return (
      key: _wrapVaultKey(
        crypto,
        vaultKey,
        password: newPassword,
        passwordKeys: newPasswordKeys,
        phrase: newPhraseKeys ?? recoveryKeys,
        authSalt: authSalt,
      ),
      notRecovered: false,
    );
  } finally {
    vaultKey.dispose();
  }
}

/// The vault key re-wrapped for `PUT /auth/recovery-key` (#3461, #3530):
/// opened with [password], the sign-in's, and wrapped under it and
/// [phraseKeys]. Null for an account with no vault. When [throwOnWrongPassword]
/// is true, a vault key that [password] does not open throws
/// [Errors.wrongCurrentPassword]; otherwise it returns null and keeps the wraps
/// it has.
Future<WrappedVaultKey?> _vaultKeyWrappedWithPhrase({
  required String password,
  AuthKeys? derivedKeys,
  required AuthKeys phraseKeys,
  required String? sessionToken,
  required Uint8List authSalt,
  bool throwOnWrongPassword = false,
}) async {
  final stored = await vaultKeyFetch(sessionToken: sessionToken);
  if (stored == null) return null;
  final crypto = await _loadAccountCrypto();
  final reuseDerived =
      derivedKeys != null &&
      listEquals(stored.byPassword.salt, authSalt) &&
      stored.kdfParams.opsLimit == KdfParams.standard.opsLimit &&
      stored.kdfParams.memLimit == KdfParams.standard.memLimit;
  final vaultKey = _openVaultKey(
    crypto,
    stored.byPassword,
    reuseDerived
        ? derivedKeys
        : crypto.deriveAuthKeys(
            password,
            stored.byPassword.salt,
            stored.kdfParams,
          ),
    keep: reuseDerived,
  );
  if (vaultKey == null) {
    if (throwOnWrongPassword) {
      throw const MessageException(Errors.wrongCurrentPassword);
    }
    return null;
  }
  try {
    return _wrapVaultKey(
      crypto,
      vaultKey,
      password: password,
      passwordKeys: derivedKeys,
      phrase: phraseKeys,
      authSalt: authSalt,
    );
  } finally {
    vaultKey.dispose();
  }
}

/// A recovery phrase the app generated, and its keys under an account's auth
/// salt (#2430). The caller disposes [keys].
typedef NewRecoveryPhrase = ({String phrase, AuthKeys keys});

/// Generates a recovery phrase and derives its keys under [salt], at the
/// cost every recovery key is derived with.
Future<NewRecoveryPhrase> _newRecoveryPhrase(Uint8List salt) =>
    AuthService.newRecoveryPhrase(salt);

/// Communicates with the quark auth API.
class AuthService {
  static Uri get _baseUri => Uri.parse(apiBaseUrl);

  /// Generates a 16-word recovery phrase and derives its keys under [salt]
  /// (#2430, #4450). The caller disposes [NewRecoveryPhrase.keys].
  static Future<NewRecoveryPhrase> newRecoveryPhrase(Uint8List salt) async {
    final crypto = await _loadChatCrypto();
    final phrase = crypto.generateRecoveryPhrase();
    return (
      phrase: phrase,
      keys: crypto.deriveRecoveryKeys(phrase, salt, KdfParams.standard),
    );
  }

  /// Unlocks or provisions both the account's chat identity and vault key
  /// during sign-in (#2416, #6119), reusing [secret]'s derived [AuthKeys] so
  /// Argon2id runs once. Disposes [recovery] when [disposeRecovery] is true.
  ///
  /// api: none
  static Future<void> unlockKeysForSignIn({
    required String password,
    required AuthSecret secret,
    AuthKeys? recovery,
    bool disposeRecovery = true,
    required String sessionToken,
    String? username,
  }) async {
    final defaultChat = identical(chatKeysOnSignIn, _defaultChatKeysOnSignIn);
    final runVault =
        defaultChat || !identical(vaultKeysOnSignIn, _defaultVaultKeysOnSignIn);
    try {
      await Future.wait([
        Future<void>(() async {
          if (defaultChat) {
            await _activeChatKeysController.signedIn(
              password: password,
              derivedKeys: secret.keys,
              phraseWrapKey: recovery?.wrapKey,
              sessionToken: sessionToken,
              authSalt: secret.salt,
            );
          } else {
            await chatKeysOnSignIn(
              password: password,
              phraseWrapKey: recovery?.wrapKey,
              sessionToken: sessionToken,
              authSalt: secret.salt,
            );
          }
        }).catchError((Object e) {
          debugPrint('[auth_service.dart] chat keys not unlocked: $e');
        }),
        if (runVault)
          Future<void>(() async {
            await vaultKeysOnSignIn(
              password: password,
              derivedKeys: secret.keys,
              phraseKeys: recovery,
              sessionToken: sessionToken,
              authSalt: secret.salt,
              username: username,
            );
          }).catchError((Object e) {
            debugPrint('[auth_service.dart] vault key not unlocked: $e');
          }),
      ]);
    } finally {
      if (disposeRecovery) recovery?.dispose();
    }
  }

  /// Re-authenticates the current signed-in session with [password] to unwrap
  /// (or provision) and cache both the account's vault key and chat identity
  /// in one Argon2id derivation (#6119).
  ///
  /// Used when a pre-existing or QR-paired session has no locally cached keys.
  /// Rejects a wrong password before writing or caching anything.
  ///
  /// api: none
  static Future<void> unlockSessionKeys(String password) async {
    final session = await _sessionAccount();
    final secret = await AuthSecret.resolve(
      username: session.username,
      password: password,
      use: AuthSecretUse.reconfirm,
      keepKeys: true,
    );
    final sessionToken = AppSettings.instance.bearerToken;
    try {
      var chatAlreadyUnlocked = false;
      try {
        await vaultKeysOnSignIn(
          password: password,
          derivedKeys: secret.keys,
          sessionToken: sessionToken,
          authSalt: secret.salt,
          username: session.username,
          allowUnrecoverable: false,
        );
      } on ApiException catch (e) {
        if (e.statusCode != 403 && e.statusCode != 404) rethrow;
      } on MessageException catch (vaultErr) {
        // Distinguish a wrong password from a vault left behind after a
        // phrase-less recovery: recovery always writes wrapped chat keys under
        // the current login password, so onlyExisting proves [password] opens
        // them without creating new keys under a wrong password.
        try {
          await _activeChatKeysController.signedIn(
            password: password,
            derivedKeys: secret.keys,
            sessionToken: sessionToken,
            authSalt: secret.salt,
            onlyExisting: true,
          );
          chatAlreadyUnlocked = true;
        } catch (_) {
          throw vaultErr;
        }
        await vaultKeysOnSignIn(
          password: password,
          derivedKeys: secret.keys,
          sessionToken: sessionToken,
          authSalt: secret.salt,
          username: session.username,
          allowUnrecoverable: true,
        );
      }

      if (!chatAlreadyUnlocked) {
        try {
          if (identical(chatKeysOnSignIn, _defaultChatKeysOnSignIn)) {
            await _activeChatKeysController.signedIn(
              password: password,
              derivedKeys: secret.keys,
              sessionToken: sessionToken,
              authSalt: secret.salt,
            );
          } else {
            await chatKeysOnSignIn(
              password: password,
              sessionToken: sessionToken,
              authSalt: secret.salt,
            );
          }
        } on ApiException catch (e) {
          if (e.statusCode != 403 && e.statusCode != 404) rethrow;
        }
      }
    } finally {
      secret.dispose();
    }
  }

  /// Sends an unauthenticated auth HTTP request without following redirects
  /// (#4873). Throws [SignInRedirectException] on any 3xx response.
  ///
  /// api: none
  static Future<http.Response> sendNoRedirect(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    String? body,
  }) => _sendNoRedirect(method, uri, headers: headers, body: body);

  /// Sends a sign-in HTTP request without following redirects (#4873).
  ///
  /// Throws [SignInRedirectException] when the server answers with any 3xx
  /// status code.
  ///
  /// api: none
  static Future<http.Response> _sendNoRedirect(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    String? body,
  }) async {
    final request = http.Request(method, uri)..followRedirects = false;
    if (headers != null) request.headers.addAll(headers);
    if (body != null) request.body = body;
    final streamed = await authHttpClientFactory()
        .send(request)
        .timeout(kAuthRequestTimeout);
    final response = await http.Response.fromStream(
      streamed,
    ).timeout(kAuthRequestTimeout);
    if (response.statusCode >= 300 && response.statusCode < 400) {
      throw SignInRedirectException(response.statusCode);
    }
    return response;
  }

  /// Checks whether initial setup has been completed on the quark and, when
  /// this app holds a session, who is signed in.
  ///
  /// api: GET /api/v1/auth/status
  static Future<AuthStatus> checkStatus() async {
    final uri = _baseUri.resolve('$apiBasePath/auth/status');
    final token = AppSettings.instance.bearerToken;
    final response = await authHttpClientFactory()
        .get(
          uri,
          headers: token == null ? null : {'Authorization': 'Bearer $token'},
        )
        .timeout(kAuthRequestTimeout);
    return _readStatus(response);
  }

  /// Asks the Quark at [hostAddress] the same question, before that address
  /// is the active host.
  ///
  /// `/auth/status` is the probe because it is the one endpoint a Quark
  /// answers to a stranger: no session, no terms, nothing configured. A
  /// non-Quark that answers anyway fails on the body, which is the point —
  /// "something is listening" is not "this is your Quark".
  ///
  /// Throws whatever the attempt threw; the caller decides what unreachable
  /// means for it.
  ///
  /// api: GET /api/v1/auth/status
  static Future<AuthStatus> checkStatusAt(String hostAddress) async {
    final client = hostProbeHttpClientFactory(hostAddress);
    try {
      final response = await client
          .get(Uri.parse(hostAddress).resolve('$apiBasePath/auth/status'))
          .timeout(kAuthRequestTimeout);
      return _readStatus(response);
    } finally {
      // Built for one probe against a host that may never become active, so
      // it is closed here rather than pooled like [sharedHttpClient].
      client.close();
    }
  }

  /// Whether a Quark answers at [hostAddress].
  ///
  /// Saving an address that nothing answers on walks the user into the rest
  /// of onboarding against a dead host (#2032), so this runs first. It never
  /// throws: unreachable is the answer, not a failure.
  static Future<bool> isReachable(String hostAddress) async {
    try {
      await checkStatusAt(hostAddress);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Whether the Quark at [hostAddress] is from before [apiBasePath] existed
  /// (#5792), so this app can't use it until it is updated: it has no status
  /// there, and still gives one at [oldApiBasePath]. Never throws; false when
  /// nothing answers.
  ///
  /// v0.74.0 refuses an unknown API path with a 401, not a 404, and an even
  /// older one that is not set up answers it with its web app.
  ///
  /// api: none
  static Future<bool> isTooOld(String hostAddress) async {
    final client = hostProbeHttpClientFactory(hostAddress);
    Future<http.Response> ask(String basePath) => client
        .get(Uri.parse(hostAddress).resolve('$basePath/auth/status'))
        .timeout(kAuthRequestTimeout);
    try {
      final response = await ask(apiBasePath);
      if (response.statusCode >= 500 || _isStatus(response)) return false;
      _readStatus(await ask(oldApiBasePath));
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  static bool _isStatus(http.Response response) {
    try {
      _readStatus(response);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// What [apps] opens on a Quark from before Music, Videos and Feeds were
  /// grantable (#5325), when other apps' grants showed them.
  static Set<String> _withFormerlyImpliedApps(Set<String> apps) =>
      Set.unmodifiable({
        ...apps,
        if (apps.contains(AppId.files)) AppId.music,
        if (apps.contains(AppId.files) || apps.contains(AppId.photos))
          AppId.videos,
        if (apps.isNotEmpty) AppId.feeds,
      });

  /// The app ids such a Quark can grant.
  static final Set<String> _firstGrantableApps = Set.unmodifiable(
    AppId.all.toSet()..removeAll({AppId.music, AppId.videos, AppId.feeds}),
  );

  static AuthStatus _readStatus(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to check auth status');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final rawApps = body['apps'];
    final Set<String>? granted = rawApps is List
        ? Set<String>.unmodifiable(rawApps.whereType<String>())
        : null;
    final rawGrantable = body['grantableApps'];
    final Set<String>? grantable = rawGrantable is List
        ? Set<String>.unmodifiable(rawGrantable.whereType<String>())
        : body['username'] == null
        ? null
        : _firstGrantableApps;
    final apps = granted == null || rawGrantable is List
        ? granted
        : _withFormerlyImpliedApps(granted);
    final landingAppProvided = body.containsKey('landingApp');
    final rawLandingApp = body['landingApp'];
    final String? landingApp =
        rawLandingApp is String && rawLandingApp.isNotEmpty
        ? rawLandingApp
        : null;
    final pinnedAppsProvided = body.containsKey('pinnedApps');
    final rawPinnedApps = body['pinnedApps'];
    final List<String> pinnedApps = rawPinnedApps is List
        ? List<String>.unmodifiable(rawPinnedApps.whereType<String>())
        : const [];
    return AuthStatus(
      setupComplete: body['setup'] as bool? ?? false,
      username: body['username'] as String?,
      isAdmin: body['isAdmin'] as bool? ?? false,
      userId: (body['userId'] as num?)?.toInt(),
      avatarUpdatedAt: (body['avatarUpdatedAt'] as num?)?.toInt(),
      accessRequestsEnabled: body['accessRequestsEnabled'] as bool? ?? false,
      shortRecoveryPhrase: body['shortRecoveryPhrase'] as bool? ?? false,
      apps: apps,
      grantableApps: grantable,
      landingApp: landingApp,
      landingAppProvided: landingAppProvided,
      pinnedApps: pinnedApps,
      pinnedAppsProvided: pinnedAppsProvided,
    );
  }

  /// The [refreshAccount] still running, if there is one.
  ///
  /// The events socket's first open can land while the start-up refresh is
  /// in flight. That open is not a reconnect, so it waits and sees whether
  /// the refresh failed before trying again (#3465).
  static Future<void>? _accountRefresh;

  /// What the last [refreshAccount] for a signed-in session threw, null when
  /// it succeeded.
  ///
  /// A failed call keeps the previous [AppSettings.isAdmin], which is false
  /// on launch. The first socket open retries once when this is set.
  static Object? _accountRefreshError;

  /// Waits out the [refreshAccount] in flight, if there is one, and answers
  /// what the last one threw, or null when [AppSettings.isAdmin] is the
  /// Quark's answer.
  ///
  /// Files waits on this before its first listing, so an admin is not listed
  /// their home and then the root (#3211). Never waits when nothing is in
  /// flight; the caller bounds the wait.
  static Future<Object?> accountSettled() async {
    final inFlight = _accountRefresh;
    if (inFlight != null) await inFlight;
    return _accountRefreshError;
  }

  /// Whether the events socket has opened once since [watchAccount].
  ///
  /// Later opens are reconnects and refresh on their own (#3209).
  static bool _openedAccountSocket = false;

  static final List<StreamSubscription<dynamic>> _accountWatchSubscriptions =
      [];

  /// Fetches the signed-in user's admin flag again into [AppSettings.isAdmin],
  /// their id and picture version into [AppSettings.userId] and
  /// [AppSettings.avatarUpdatedAt], whether their recovery phrase is short
  /// into [AppSettings.shortRecoveryPhrase] (#3183), the beta feature flags into
  /// [AppSettings.featureFlags], and the Quark's theme color and the user's own
  /// into [AppSettings.themeColor] (#2740). The Quark's theme color needs no session,
  /// so it is fetched for the sign-in page too. With a session, the personal
  /// preferences are synced with the account (#1914).
  ///
  /// Without a session there is no admin and no account. A failed call keeps
  /// the last known value: it only decides what the app shows, and the Quark
  /// still refuses admin-only requests from a non-admin. [watchAccount] asks
  /// again on the events socket's first open when this fails, so a start-up
  /// miss does not leave [AppSettings.isAdmin] false for the session (#3465).
  static Future<void> refreshAccount() {
    final run = _refreshAccount();
    _accountRefresh = run;
    return run.whenComplete(() {
      if (identical(_accountRefresh, run)) _accountRefresh = null;
    });
  }

  static Future<void> _refreshAccount() async {
    final settings = AppSettings.instance;
    final host = settings.activeHost;
    final token = settings.sessionToken;
    unawaited(SettingsService.refreshThemeColor());
    if (token == null) {
      settings.isAdmin.value = false;
      settings.clearApps();
      settings.clearLandingApp();
      settings.clearPinnedApps();
      settings.userId.value = null;
      settings.avatarUpdatedAt.value = null;
      settings.shortRecoveryPhrase.value = false;
      settings.featureFlags.value = const [];
      _accountRefreshError = null;
      return;
    }
    unawaited(FeatureFlagsService.refresh());
    unawaited(SettingsService.refreshPersonalSettings());
    unawaited(SettingsService.refreshPhotoMap());
    try {
      final status = await checkStatus();
      if (settings.activeHost != host || settings.sessionToken != token) return;
      settings.isAdmin.value = status.isAdmin;
      settings.userId.value = status.userId;
      settings.avatarUpdatedAt.value = status.avatarUpdatedAt;
      settings.shortRecoveryPhrase.value = status.shortRecoveryPhrase;
      if (status.username != null) {
        await settings.setUsername(status.username);
        await settings.recordKeyedAccount(
          status.username!,
          auth: true,
          recovery: status.shortRecoveryPhrase,
        );
      }
      if (status.landingAppProvided) {
        await settings.setLandingApp(status.landingApp);
      }
      if (status.pinnedAppsProvided) {
        await settings.setPinnedApps(status.pinnedApps);
      }
      settings.setApps(status.effectiveApps, grantable: status.grantableApps);
      _accountRefreshError = null;
    } catch (e) {
      _accountRefreshError = e;
      debugPrint('[auth_service.dart] refreshAccount failed: $e');
    }
  }

  /// Keeps [AppSettings.isAdmin] current for the life of the app.
  ///
  /// Refreshes now, whenever the session changes (sign-in, sign-out, a 401,
  /// switching Quarks), and whenever the Quark reports an account's role
  /// changed, so a demoted admin loses admin-only entries without signing out.
  /// The Quark closes the socket of the account whose role changed instead of
  /// sending it that event, so every reconnect refreshes too. The first
  /// connection does not refresh on its own: the refresh below already covers
  /// a successful start, and following the open as well asked the Quark
  /// everything twice on every load (#3209). A failed start-up refresh is the
  /// exception. The first open, which is not a reconnect, tries it once more
  /// (#3465).
  static void watchAccount() {
    stopWatchingAccount();
    AppSettings.instance.sessionTokenNotifier.addListener(refreshAccount);
    // Switching between two Quarks that are both signed out moves no session,
    // and the sign-in page still wants the new Quark's theme color (#2740).
    AppSettings.instance.activeHostNotifier.addListener(
      SettingsService.refreshThemeColor,
    );
    _accountWatchSubscriptions.add(
      EventsService.instance.events.listen(_onAccountEvent),
    );
    // A photo written over on the Quark drops its cached bytes here.
    _accountWatchSubscriptions.add(
      EventsService.instance.events.listen(PhotoDiskCache.evictChanged),
    );
    // Subscribed before [EventsService.start], so the first open is not missed.
    _accountWatchSubscriptions.add(
      EventsService.instance.connections.listen(
        (_) => _onAccountSocketOpened(),
      ),
    );
    _accountWatchSubscriptions.add(
      EventsService.instance.reconnects.listen((_) => refreshAccount()),
    );
    EventsService.instance.start();
    refreshAccount();
  }

  /// Drops the listeners [watchAccount] installed.
  ///
  /// [watchAccount] calls this first, so a later call replaces those listeners
  /// instead of stacking a second copy. Safe when nothing is watching.
  @visibleForTesting
  static void stopWatchingAccount() {
    AppSettings.instance.sessionTokenNotifier.removeListener(refreshAccount);
    AppSettings.instance.activeHostNotifier.removeListener(
      SettingsService.refreshThemeColor,
    );
    for (final subscription in _accountWatchSubscriptions) {
      subscription.cancel();
    }
    _accountWatchSubscriptions.clear();
    _accountRefresh = null;
    _accountRefreshError = null;
    _openedAccountSocket = false;
  }

  static void _onAccountEvent(FileEvent event) {
    if (event.kind == 'account_changed') refreshAccount();
    // An admin flipped a beta on or off; members follow it live (#2542).
    if (event.kind == 'feature_flag_changed') FeatureFlagsService.refresh();
    // An admin changed the Quark's default theme color (#2740).
    if (event.kind == 'public_settings_changed') {
      SettingsService.refreshThemeColor();
    }
  }

  /// Retries a failed start-up [refreshAccount] on the socket's first open.
  ///
  /// The open often lands before that call has heard back. Waiting for it
  /// keeps a successful start to one load (#3209) and still recovers when it
  /// failed (#3465). A later open is a reconnect and refreshes on its own,
  /// including when this one retry also failed.
  static void _onAccountSocketOpened() {
    if (_openedAccountSocket) return;
    _openedAccountSocket = true;
    unawaited(_retryAccountRefreshIfFailed());
  }

  static Future<void> _retryAccountRefreshIfFailed() async {
    final inFlight = _accountRefresh;
    if (inFlight != null) await inFlight;
    if (_accountRefreshError == null) return;
    _accountRefreshError = null;
    await refreshAccount();
  }

  /// Creates the owner account on first boot.
  /// Returns a [SetupResult] containing the session token and the recovery
  /// phrase the app generated, which is shown exactly once — the caller must
  /// surface it.
  ///
  /// api: POST /api/v1/auth/setup
  static Future<SetupResult> setup({
    required String username,
    required String password,
  }) async {
    final uri = _baseUri.resolve('$apiBasePath/auth/setup');
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.newCredential,
      keepKeys: true,
    );
    try {
      final mine = await _newRecoveryPhrase(secret.salt);
      final Map<String, dynamic> body;
      try {
        body = await _postNewAccount(
          uri,
          username: username,
          secret: secret,
          mine: mine,
          context: 'Setup failed',
        );
      } catch (_) {
        mine.keys.dispose();
        rethrow;
      }
      final token = body['token'] as String;
      await AppSettings.instance.recordKeyedAccount(
        username,
        auth: true,
        recovery: true,
      );
      await AppSettings.instance.setSessionToken(token);
      await AppSettings.instance.setUsername(username);
      await unlockKeysForSignIn(
        password: password,
        secret: secret,
        recovery: mine.keys,
        sessionToken: token,
        username: username,
      );
      return SetupResult(sessionToken: token, recoveryPhrase: mine.phrase);
    } finally {
      secret.dispose();
    }
  }

  /// Authenticates with username and password, returns a session token.
  ///
  /// The Quark is sent an auth key derived from [password] (#2430). The
  /// password goes beside it only once, to move an account the Quark marks
  /// `legacy` to the key; see [AuthSecret] for that and for the Quarks and
  /// accounts that are refused instead. When the account has TOTP two-factor
  /// authentication enabled and [totpCode] is omitted, throws
  /// [TotpRequiredException] (#1341).
  ///
  /// api: POST /api/v1/auth/login
  static Future<LoginResult> login({
    required String username,
    required String password,
    String? totpCode,
    bool allowLegacyDowngrade = false,
  }) async {
    final uri = _baseUri.resolve('$apiBasePath/auth/login');
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.signIn,
      allowLegacyDowngrade: allowLegacyDowngrade,
      keepKeys: true,
    );
    try {
      final trimmedTotp = totpCode?.trim();
      final response = await _sendNoRedirect(
        'POST',
        uri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'username': username,
          'password': ?secret.password,
          'authKey': secret.authKey,
          if (trimmedTotp != null && trimmedTotp.isNotEmpty)
            'totpCode': trimmedTotp,
        }),
      );
      if (response.statusCode == 401) {
        _throwUnauthorizedLogin(response.body);
      }
      if (response.statusCode == 403) {
        _throwAccountRefusal(response.body, 'Login failed');
      }
      throwUnlessOk(response, 'Login failed', orMessage: true);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final token = body['token'] as String;
      final String? phrase;
      // An account with no recovery key, such as one an admin created, is
      // given a phrase the app makes (#2430), wrapping both Chat and Vault
      // under it (#6119).
      if (body['legacyRecovery'] == true) {
        phrase = await _rotateRecoveryPhrase(
          password: password,
          secret: secret,
          sessionToken: token,
          username: username,
        );
        if (phrase == null) {
          await unlockKeysForSignIn(
            password: password,
            secret: secret,
            sessionToken: token,
            username: username,
          );
        }
      } else {
        phrase = null;
        await unlockKeysForSignIn(
          password: password,
          secret: secret,
          sessionToken: token,
          username: username,
        );
      }
      await AppSettings.instance.recordKeyedAccount(
        username,
        auth: true,
        recovery: body['legacyRecovery'] != true || phrase != null,
      );
      final result = LoginResult(
        sessionToken: token,
        username: username,
        recoveryPhrase: phrase,
      );
      // A recovery phrase is never shown again (#1873). Storing the token now
      // would let the router swap the login page for /files before the phrase
      // was shown, so the caller stores it with [acceptSession] once the phrase
      // has been acknowledged.
      if (phrase == null) await acceptSession(result);
      return result;
    } finally {
      secret.dispose();
    }
  }

  /// Gives the account a recovery phrase the app generated, for one that has
  /// no recovery key (#2430), and returns it, or null when that failed.
  ///
  /// See [_putNewRecoveryPhrase]. A failure is logged and nothing else: the
  /// sign-in stands, and the next one tries again. So does one whose chat
  /// keys would not open, since only they can be re-wrapped.
  static Future<String?> _rotateRecoveryPhrase({
    required String password,
    required AuthSecret secret,
    required String sessionToken,
    String? username,
  }) async {
    try {
      return await _putNewRecoveryPhrase(
        password: password,
        secret: secret,
        sessionToken: sessionToken,
        username: username,
        provisionMissingVault: true,
      );
    } catch (e) {
      debugPrint('[auth_service.dart] recovery phrase not rotated: $e');
      return null;
    }
  }

  /// Gives the signed-in account a new recovery phrase from Settings, for
  /// one whose phrase is short (#3183) or any other (#5225), and returns it
  /// to show once.
  ///
  /// [password] is the account's, which re-confirms the caller as
  /// [changePassword]'s current password does, and opens the chat keys and
  /// vault key to re-wrap under the new phrase. A wrong one throws
  /// [Errors.wrongCurrentPassword], and the old phrase stays. On success the
  /// account is refreshed, so [AppSettings.shortRecoveryPhrase] clears.
  static Future<String> rotateRecoveryPhrase({required String password}) async {
    final session = await _sessionAccount();
    final secret = await AuthSecret.resolve(
      username: session.username,
      password: password,
      use: AuthSecretUse.reconfirm,
      keepKeys: true,
    );
    final String phrase;
    try {
      phrase = await _putNewRecoveryPhrase(
        password: password,
        secret: secret,
        sessionToken: AppSettings.instance.bearerToken,
        username: session.username,
      );
    } finally {
      secret.dispose();
    }
    await AppSettings.instance.recordKeyedAccount(
      session.username,
      auth: true,
      recovery: true,
    );
    await refreshAccount();
    return phrase;
  }

  /// Generates a recovery phrase and registers its recovery key with
  /// `PUT /auth/recovery-key`, with how many words it has (#3183), and
  /// returns it.
  ///
  /// Unlocks the chat keys first, since their phrase wrap has to move to the
  /// new phrase. The Quark stores the re-wrapped keys in the same
  /// transaction, as it does the vault key, opened with [password] and
  /// wrapped under both (#3461, #6119). The phrase is returned only once the
  /// Quark answers 204; until then the account keeps the one it had.
  ///
  /// [sessionToken] is a session the app may not have stored yet, or null for
  /// the stored one (a cookie session sends none). A 403 `incorrect password`
  /// throws [Errors.wrongCurrentPassword].
  ///
  /// api: PUT /api/v1/auth/recovery-key
  static Future<String> _putNewRecoveryPhrase({
    required String password,
    required AuthSecret secret,
    required String? sessionToken,
    String? username,
    bool provisionMissingVault = false,
  }) async {
    final mine = await _newRecoveryPhrase(secret.salt);
    final defaultChat = identical(chatKeysOnSignIn, _defaultChatKeysOnSignIn);
    final runVaultController =
        defaultChat || !identical(vaultKeysOnSignIn, _defaultVaultKeysOnSignIn);
    try {
      final chatKeys = defaultChat
          ? await _activeChatKeysController.signedIn(
              password: password,
              derivedKeys: secret.keys,
              phraseWrapKey: mine.keys.wrapKey,
              sessionToken: sessionToken,
              authSalt: secret.salt,
            )
          : await chatKeysOnSignIn(
              password: password,
              phraseWrapKey: mine.keys.wrapKey,
              sessionToken: sessionToken,
              authSalt: secret.salt,
            );
      WrappedVaultKey? vaultKey;
      if (provisionMissingVault && runVaultController) {
        try {
          vaultKey = await vaultKeysOnSignIn(
            password: password,
            derivedKeys: secret.keys,
            phraseKeys: mine.keys,
            sessionToken: sessionToken,
            authSalt: secret.salt,
            username: username,
            deferPut: true,
          );
        } on ApiException catch (e) {
          if (e.statusCode != 403 && e.statusCode != 404) rethrow;
        }
      } else {
        vaultKey = await _vaultKeyWrappedWithPhrase(
          password: password,
          derivedKeys: secret.keys,
          phraseKeys: mine.keys,
          sessionToken: sessionToken,
          authSalt: secret.salt,
        );
      }
      await _sendRecoveryKeyPut(
        sessionToken: sessionToken,
        body: {
          // The re-confirmation takes the auth key, never the password.
          'password': secret.authKey,
          'recoveryKey': mine.keys.authKey,
          'recoveryPhraseWords': recoveryPhraseWords,
          'chatKeys': ?chatKeys?.toJson(),
          'vaultKey': ?vaultKey?.toJson(),
        },
        failureMessage: 'Recovery phrase not rotated',
      );
      if (chatKeys != null) _activeChatKeysController.markPhraseWrapped();
      if (vaultKey != null) _activeVaultController.markPhraseWrapped(vaultKey);
      return mine.phrase;
    } finally {
      mine.keys.dispose();
    }
  }

  /// Adds a recovery-phrase wrap to the signed-in account's chat identity
  /// and/or vault key by confirming the account's existing [recoveryPhrase]
  /// against its stored recovery key without rotating the phrase (#3530).
  ///
  /// The Quark receives only auth/recovery keys and wrapped secrets, never
  /// [password], [recoveryPhrase], a wrap key, or the vault key. Throws
  /// [Errors.wrongCurrentPassword] for a wrong login password and
  /// [Errors.wrongRecoveryPhrase] when [recoveryPhrase] does not match the
  /// account's stored recovery key before anything is written.
  ///
  /// api: PUT /api/v1/auth/recovery-key
  static Future<void> addRecoveryPhraseWrap({
    required String password,
    required String recoveryPhrase,
  }) async {
    final session = await _sessionAccount();
    final secret = await AuthSecret.resolve(
      username: session.username,
      password: password,
      use: AuthSecretUse.reconfirm,
      keepKeys: true,
    );
    final crypto = await _loadChatCrypto();
    final phraseKeys = crypto.deriveRecoveryKeys(
      recoveryPhrase,
      secret.salt,
      KdfParams.standard,
    );
    try {
      final sessionToken = AppSettings.instance.bearerToken;
      final chatKeys = await chatKeysForRecoveryPhraseWrap(
        currentPassword: password,
        phraseWrapKey: phraseKeys.wrapKey,
        authSalt: secret.salt,
      );
      final vaultKey = await _vaultKeyWrappedWithPhrase(
        password: password,
        derivedKeys: secret.keys,
        phraseKeys: phraseKeys,
        sessionToken: sessionToken,
        authSalt: secret.salt,
        throwOnWrongPassword: true,
      );
      if (chatKeys == null && vaultKey == null) return;
      await _sendRecoveryKeyPut(
        sessionToken: sessionToken,
        body: {
          'password': secret.authKey,
          'currentRecoveryKey': phraseKeys.authKey,
          'chatKeys': ?chatKeys?.toJson(),
          'vaultKey': ?vaultKey?.toJson(),
        },
        failureMessage: 'Recovery phrase backup not added',
      );
      if (chatKeys != null) _activeChatKeysController.markPhraseWrapped();
      if (vaultKey != null) _activeVaultController.markPhraseWrapped(vaultKey);
      await AppSettings.instance.recordKeyedAccount(
        session.username,
        auth: true,
        recovery: true,
      );
    } finally {
      phraseKeys.dispose();
      secret.dispose();
    }
  }

  /// api: none
  static Future<void> _sendRecoveryKeyPut({
    required String? sessionToken,
    required Map<String, dynamic> body,
    required String failureMessage,
  }) async {
    final response = await authHttpClientFactory()
        .put(
          _baseUri.resolve('$apiBasePath/auth/recovery-key'),
          headers: {
            'Authorization': ?(sessionToken == null
                ? _authorization
                : 'Bearer $sessionToken'),
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(kAuthRequestTimeout);
    if (response.statusCode == 401) throw const UnauthorizedException();
    if (response.statusCode != 204) {
      final errorBody = serverErrorText(response.body, orMessage: true);
      if (response.statusCode == 403) {
        if (errorBody == 'incorrect password') {
          throw const MessageException(Errors.wrongCurrentPassword);
        }
        if (errorBody == 'invalid recovery phrase') {
          throw const MessageException(Errors.wrongRecoveryPhrase);
        }
      }
      throw ApiException(response.statusCode, failureMessage);
    }
  }

  /// Signs this app in to the active Quark with the one-time [code] from the
  /// QR code a signed-in browser showed (#2345), as the account that showed
  /// it. Nothing about the account's password is known here, so the chat
  /// keys are not unlocked, as after any sign-in that never saw it.
  ///
  /// A code the Quark no longer honors — run out, used, or its browser signed
  /// out — throws [MessageException] with [Errors.connectCodeExpired].
  ///
  /// api: POST /api/v1/auth/connect-code/redeem
  static Future<void> redeemConnectCode(String code) async {
    final response = await _sendNoRedirect(
      'POST',
      _baseUri.resolve('$apiBasePath/auth/connect-code/redeem'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'code': code}),
    );
    if (response.statusCode == 404) {
      throw const MessageException(Errors.connectCodeExpired);
    }
    throwUnlessOk(response, 'Connect failed');
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    await acceptSession(
      LoginResult(
        sessionToken: body['token'] as String,
        username: body['username'] as String,
      ),
    );
  }

  /// Stores [result]'s session and username, which is what signs the app in.
  ///
  /// [login] does this itself unless the result carries a recovery phrase.
  /// Every explicit sign-in ends here and a launch on a stored session never
  /// does, so this is also where Files is told to say "welcome back".
  static Future<void> acceptSession(LoginResult result) async {
    await AppSettings.instance.setSessionToken(result.sessionToken);
    await AppSettings.instance.setUsername(result.username);
    // Last, so the greeting is published with the name already stored. Here
    // rather than in the login page's success callback: storing the token
    // above lets the router leave /login, and a page that has been unmounted
    // by then never runs its callback (#2022).
    AppSettings.instance.greetSignIn();
  }

  /// Resets [username]'s password using that account's recovery phrase and
  /// returns a new session.
  ///
  /// The account's chat keys are opened with the phrase first and sent back
  /// re-wrapped under [newPassword] in the same request, so recovering keeps
  /// chat history (#2416). A phrase that opens nothing fails here, before the
  /// password changes. The vault key is carried over the same way when its
  /// phrase wrap opens (#3461); a vault with no phrase wrap stays under the
  /// lost password, since nothing else opens it.
  ///
  /// The Quark is sent the new password's auth key, never the password
  /// (#2430). What stands in for the phrase follows `GET /auth/salt`. An
  /// account with a recovery key is sent the key derived from
  /// [recoveryPhrase], never the phrase. One without (`legacyRecovery`) can
  /// only be checked by the phrase, so it is sent once, beside the recovery
  /// key of a new phrase the app generates, and the result's
  /// [LoginResult.recoveryPhrase] carries that phrase to show. Unless
  /// [allowLegacyDowngrade] is set after explicit user confirmation, a
  /// `legacyRecovery` claim for an account this device has already seen hold a
  /// recovery key on this Quark is refused with
  /// [UnexpectedLegacyClaimException] (#2784).
  ///
  /// api: POST /api/v1/auth/recover
  static Future<LoginResult> recover({
    required String username,
    required String recoveryPhrase,
    required String newPassword,
    bool allowLegacyDowngrade = false,
  }) async {
    // The salt asked for now is the one the Quark keeps with the new key.
    final secret = await AuthSecret.resolve(
      username: username,
      password: newPassword,
      use: AuthSecretUse.newCredential,
      keepKeys: true,
    );
    AuthKeys? typed;
    NewRecoveryPhrase? next;
    try {
      final legacy = secret.legacyRecovery;
      if (legacy &&
          !allowLegacyDowngrade &&
          AppSettings.instance.hasKeyedRecovery(username)) {
        throw UnexpectedLegacyClaimException(
          username: username,
          kind: LegacyClaimKind.recoveryPhrase,
        );
      }
      final crypto = await _loadChatCrypto();
      typed = legacy
          ? null
          : crypto.deriveRecoveryKeys(
              recoveryPhrase,
              secret.salt,
              KdfParams.standard,
            );
      next = legacy ? await _newRecoveryPhrase(secret.salt) : null;
      final chatKeys =
          identical(chatKeysForRecovery, _defaultChatKeysForRecovery)
          ? await _activeChatKeysController.keysForRecovery(
              username: username,
              recoveryPhrase: recoveryPhrase,
              recoveryKeys: typed,
              newPhraseWrapKey: next?.keys.wrapKey,
              newPassword: newPassword,
              newPasswordKeys: secret.keys,
              authSalt: secret.salt,
            )
          : await chatKeysForRecovery(
              username: username,
              recoveryPhrase: recoveryPhrase,
              recoveryKeys: typed,
              newPhraseWrapKey: next?.keys.wrapKey,
              newPassword: newPassword,
              authSalt: secret.salt,
            );
      final vaultRecovery = await _vaultKeyForRecovery(
        username: username,
        recoveryPhrase: recoveryPhrase,
        recoveryKeys: typed,
        newPhraseKeys: next?.keys,
        newPassword: newPassword,
        newPasswordKeys: secret.keys,
        authSalt: secret.salt,
      );
      final response = await _sendNoRedirect(
        'POST',
        _baseUri.resolve('$apiBasePath/auth/recover'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'username': username,
          if (typed != null)
            'recoveryKey': typed.authKey
          else
            'recoveryPhrase': recoveryPhrase,
          'newAuthKey': secret.authKey,
          'newRecoveryKey': ?next?.keys.authKey,
          if (next != null) 'recoveryPhraseWords': recoveryPhraseWords,
          'chatKeys': chatKeys.toJson(),
          'vaultKey': ?vaultRecovery.key?.toJson(),
        }),
      );
      // A pending or disabled account is refused like a sign-in (#1908).
      if (response.statusCode == 403) {
        _throwAccountRefusal(response.body, 'Recovery failed');
      }
      throwUnlessOk(response, 'Recovery failed', orMessage: true);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final token = body['token'] as String;
      await AppSettings.instance.recordKeyedAccount(
        username,
        auth: true,
        recovery: true,
      );
      await AppSettings.instance.setSessionToken(token);
      await AppSettings.instance.setUsername(username);
      await unlockKeysForSignIn(
        password: newPassword,
        secret: secret,
        recovery: !vaultRecovery.notRecovered && vaultRecovery.key == null
            ? (next?.keys ?? typed)
            : null,
        disposeRecovery: false,
        sessionToken: token,
        username: username,
      );
      return LoginResult(
        sessionToken: token,
        username: username,
        recoveryPhrase: next?.phrase,
        vaultNotRecovered: vaultRecovery.notRecovered,
      );
    } finally {
      typed?.dispose();
      next?.keys.dispose();
      secret.dispose();
    }
  }

  /// [username]'s wrapped chat identity, for recovery, which has no session
  /// (#2416). The Quark checks the credential first, as `/auth/recover` does,
  /// and changes nothing. Exactly one of [recoveryKey], the key derived from
  /// the phrase, and [recoveryPhrase], for an account with no recovery key
  /// yet, is sent (#2430). Null when the account has no chat keys.
  ///
  /// A wrong phrase throws the Quark's own text; a pending or disabled
  /// account is refused as a sign-in is.
  ///
  /// api: POST /api/v1/auth/recover/keys
  static Future<WrappedChatKeys?> fetchRecoveryChatKeys({
    required String username,
    String? recoveryPhrase,
    String? recoveryKey,
  }) async {
    final json = await _postRecoveryCheck(
      '$apiBasePath/auth/recover/keys',
      username: username,
      recoveryPhrase: recoveryPhrase,
      recoveryKey: recoveryKey,
    );
    return json == null ? null : WrappedChatKeys.fromJson(json);
  }

  /// [username]'s wrapped vault key, for recovery (#3461): the vault's half
  /// of [fetchRecoveryChatKeys], checked and answered the same way. Null when
  /// the account has no vault.
  ///
  /// api: POST /api/v1/auth/recover/vault-key
  static Future<WrappedVaultKey?> fetchRecoveryVaultKey({
    required String username,
    String? recoveryPhrase,
    String? recoveryKey,
  }) async {
    final json = await _postRecoveryCheck(
      '$apiBasePath/auth/recover/vault-key',
      username: username,
      recoveryPhrase: recoveryPhrase,
      recoveryKey: recoveryKey,
    );
    return json == null ? null : WrappedVaultKey.fromJson(json);
  }

  /// Posts a recovery credential to [path], which checks it as
  /// `/auth/recover` does and changes nothing, and returns the 2xx body, or
  /// null for a 404.
  ///
  /// api: none
  static Future<Map<String, dynamic>?> _postRecoveryCheck(
    String path, {
    required String username,
    String? recoveryPhrase,
    String? recoveryKey,
  }) async {
    final uri = _baseUri.resolve(path);
    final response = await _sendNoRedirect(
      'POST',
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': username,
        'recoveryPhrase': ?recoveryPhrase,
        'recoveryKey': ?recoveryKey,
      }),
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode == 403) {
      _throwAccountRefusal(response.body, 'Recovery failed');
    }
    throwUnlessOk(response, 'Recovery failed', orMessage: true);
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Asks this Quark for an account (#1908) and returns the new account's
  /// recovery phrase, which is shown once. The app generates it and sends
  /// only its recovery key (#2430).
  ///
  /// No session comes back: an admin approves the account before it can sign
  /// in. A Quark that is not taking requests, or has not been set up, answers
  /// 404, which reads as [Errors.accessRequestsOff]. Any other refusal, such
  /// as a taken username, passes on the Quark's own text.
  ///
  /// api: POST /api/v1/auth/request-account
  static Future<String> requestAccount({
    required String username,
    required String password,
  }) async {
    final uri = _baseUri.resolve('$apiBasePath/auth/request-account');
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.newCredential,
    );
    final mine = await _newRecoveryPhrase(secret.salt);
    try {
      await _postNewAccount(
        uri,
        username: username,
        secret: secret,
        mine: mine,
        context: 'Account request failed',
        notFound: Errors.accessRequestsOff,
      );
      await AppSettings.instance.recordKeyedAccount(
        username,
        auth: true,
        recovery: true,
      );
      return mine.phrase;
    } finally {
      // The account's chat keys are made at its first sign-in, which has no
      // phrase to wrap them under.
      mine.keys.dispose();
    }
  }

  /// Posts a new account's credentials to [uri] and returns the 2xx body:
  /// [secret]'s auth key and [mine]'s recovery key. A 404 throws [notFound]
  /// when it is set.
  ///
  /// api: none
  static Future<Map<String, dynamic>> _postNewAccount(
    Uri uri, {
    required String username,
    required AuthSecret secret,
    required NewRecoveryPhrase mine,
    required String context,
    String? notFound,
  }) async {
    final response = await _sendNoRedirect(
      'POST',
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': username,
        'authKey': secret.authKey,
        'recoveryKey': mine.keys.authKey,
        'recoveryPhraseWords': recoveryPhraseWords,
      }),
    );
    if (response.statusCode == 404 && notFound != null) {
      throw MessageException(notFound);
    }
    throwUnlessOk(response, context, orMessage: true);
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// The salt [username]'s auth key is derived with, whether the account is
  /// `legacy`, with no auth key yet, and whether it is `legacyRecovery`, with
  /// no recovery key yet (#2430): `GET /auth/salt`, which needs no session.
  /// Null from a Quark that has no such endpoint; `legacyRecovery` is null
  /// from one that does not report it.
  ///
  /// An older Quark does not answer 404 alone. Without a session it refuses an
  /// unknown API path with a 401, and before setup its web fallback answers
  /// 200 with the app's `index.html`, so a 2xx with no salt in it counts too.
  ///
  /// api: GET /api/v1/auth/salt
  static Future<({Uint8List salt, bool legacy, bool? legacyRecovery})?>
  fetchAuthSalt(String username) async {
    // Verify the Quark's server identity before sending the username to
    // /auth/salt or any credentials to /auth/login (#4873).
    await IdentityService.verifyActiveHostForSignIn(
      client: authHttpClientFactory(),
    );
    final response = await _sendNoRedirect(
      'GET',
      _baseUri
          .resolve('$apiBasePath/auth/salt')
          .replace(queryParameters: {'username': username}),
    );
    final status = response.statusCode;
    if (status == 401 || status == 404) return null;
    if (status < 200 || status >= 300) {
      throw ApiException(status, 'Failed to fetch the auth salt');
    }
    Object? body;
    try {
      body = jsonDecode(response.body);
    } on FormatException {
      return null;
    }
    if (body is! Map) return null;
    final salt = body['salt'];
    if (salt is! String) return null;
    final legacyRecovery = body['legacyRecovery'];
    return (
      salt: base64Decode(salt),
      legacy: body['legacy'] == true,
      legacyRecovery: legacyRecovery is bool ? legacyRecovery : null,
    );
  }

  /// Changes the signed-in account's password from [currentPassword] to
  /// [newPassword] with `PUT /auth/password` (#3022). The session stays.
  ///
  /// The Quark is sent the two passwords' auth keys, never the passwords
  /// (#2430): the current one's re-confirms the caller, as it does for
  /// [deleteAccount]. The account's chat keys are opened with
  /// [currentPassword] first and sent re-wrapped under [newPassword] in the
  /// same request, so chat history survives the change, and so is the vault
  /// key (#3461). A current password that opens no chat keys fails here,
  /// before anything is sent; a vault key it does not open is left out and
  /// stays under the password it was made with.
  ///
  /// A wrong current password throws [Errors.wrongCurrentPassword], and
  /// nothing changed.
  ///
  /// api: PUT /api/v1/auth/password
  static Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final session = await _sessionAccount();
    final current = await AuthSecret.resolve(
      username: session.username,
      password: currentPassword,
      use: AuthSecretUse.reconfirm,
    );
    // ponytail: asks for the salt a second time rather than teaching
    // AuthSecret to derive two keys from one answer.
    final next = await AuthSecret.resolve(
      username: session.username,
      password: newPassword,
      use: AuthSecretUse.newCredential,
    );
    final chatKeys = await chatKeysForPasswordChange(
      currentPassword: currentPassword,
      newPassword: newPassword,
      authSalt: next.salt,
    );
    final vaultKey = await _vaultKeyForPasswordChange(
      currentPassword: currentPassword,
      newPassword: newPassword,
      authSalt: next.salt,
    );
    final response = await authHttpClientFactory()
        .put(
          _baseUri.resolve('$apiBasePath/auth/password'),
          headers: {
            'Authorization': ?session.authorization,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            // The re-confirmation takes the auth key, never the password.
            'password': current.authKey,
            'newAuthKey': next.authKey,
            'chatKeys': ?chatKeys?.toJson(),
            'vaultKey': ?vaultKey?.toJson(),
          }),
        )
        .timeout(kAuthRequestTimeout);
    if (response.statusCode == 401) throw const UnauthorizedException();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = serverErrorText(response.body, orMessage: true);
      // ErrIncorrectPassword in authutil, as [_deleteAspects] reads it.
      if (response.statusCode == 403 && body == 'incorrect password') {
        throw const MessageException(Errors.wrongCurrentPassword);
      }
      // The status alone: the Quark's text for a refused key is not copy.
      throw ApiException(response.statusCode, 'Password change failed');
    }
    await AppSettings.instance.recordKeyedAccount(session.username, auth: true);
  }

  /// Stores [wrapped], a vault key wrapped again under the password the
  /// account already signs in with, without changing that password (#3664).
  ///
  /// `PUT /auth/password` carries [authKey] as both `password` and
  /// `newAuthKey`, and [wrapped] as `vaultKey`. No chat keys go with it.
  /// Other sessions of the account are signed out, as any call to that route
  /// does; this session stays. [VaultService.putKey] cannot do this: it
  /// refuses a key that exists.
  ///
  /// A 204 stores it. A 403, an auth key that is not the account's, throws
  /// [ApiException] with that status. The caller decides what to tell the user.
  ///
  /// api: PUT /api/v1/auth/password
  static Future<void> replaceVaultKeyWrap(
    WrappedVaultKey wrapped,
    String authKey,
  ) async {
    final session = await _sessionAccount();
    final response = await authHttpClientFactory()
        .put(
          _baseUri.resolve('$apiBasePath/auth/password'),
          headers: {
            'Authorization': ?session.authorization,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'password': authKey,
            'newAuthKey': authKey,
            'vaultKey': wrapped.toJson(),
          }),
        )
        .timeout(kAuthRequestTimeout);
    if (response.statusCode == 401) throw const UnauthorizedException();
    if (response.statusCode == 403) throw const ApiException(403);
    throwUnlessOk(response, 'store the vault key', serverText: false);
  }

  /// The `Authorization` header value for the stored session, null when the
  /// request carries none: signed out, or a cookie session.
  static String? get _authorization {
    final token = AppSettings.instance.bearerToken;
    return token == null ? null : 'Bearer $token';
  }

  /// The stored session's `Authorization` header value (null for a cookie
  /// session) and the account it is for, which a request that re-confirms the
  /// password needs. Throws [UnauthorizedException] when signed out or the
  /// account is unknown.
  static Future<({String? authorization, String username})>
  _sessionAccount() async {
    if (AppSettings.instance.sessionToken == null) {
      throw const UnauthorizedException();
    }
    final authorization = _authorization;
    // A session that predates the app recording its username asks the Quark.
    final username =
        AppSettings.instance.username ?? (await checkStatus()).username;
    if (username == null) throw const UnauthorizedException();
    return (authorization: authorization, username: username);
  }

  /// Logs out — clears the in-memory session token and notifies the server.
  ///
  /// A cookie session has no token to send, and the request still goes out:
  /// it is what ends the session on the Quark and clears the cookie.
  ///
  /// It also forgets this phone's remote-access node and pairing for the
  /// Quark, so whoever signs in next does not inherit them (#3785), and the
  /// account's photos cached (#4221) and unsaved document drafts kept (#5390)
  /// on this device.
  ///
  /// api: POST /api/v1/auth/logout
  static Future<void> logout() async {
    // Nothing below belongs to the demo account, and once it is gone the
    // active Quark is a real one again (#5668).
    if (AppSettings.instance.demoMode.value) {
      return AppSettings.instance.setDemoMode(false);
    }
    final signedIn = AppSettings.instance.sessionToken != null;
    final authorization = _authorization;
    await _forgetPhotos();
    await _forgetOfflineBooks();
    _forgetDocumentDrafts();
    await _forgetVaultBiometricKey();
    await _forgetVaultAutofillCache();
    await _forgetVaultAutofillQuickType();
    await forgetSessionKeysForHost(AppSettings.instance.activeHost);
    await PushNotificationsController.instance.unregisterCurrentDevice();
    await AppSettings.instance.setSessionToken(null);
    await _forgetDevice();
    if (!signedIn) return;
    try {
      final uri = _baseUri.resolve('$apiBasePath/auth/logout');
      await authHttpClientFactory()
          .post(uri, headers: {'Authorization': ?authorization})
          .timeout(kAuthRequestTimeout);
    } catch (_) {
      // Best-effort — token is already cleared locally.
    }
  }

  /// Deletes the signed-in user's account on the current Quark, and nothing
  /// else (#1762).
  ///
  /// This is the App Store Guideline 5.1.1(v) path. It selects `account` and
  /// none of the three appliance-wide aspects the endpoint also offers: those
  /// are a factory reset, they go through [resetQuark], and nothing reachable
  /// from "Delete account" may reach them. Two intents, two call sites, so no
  /// stray parameter can turn one into the other.
  ///
  /// [password] is the account's password, which the Quark checks before
  /// deleting anything, so holding a session is not on its own consent to
  /// delete the account (#2346).
  static Future<DeleteAccountResult> deleteAccount({
    required String password,
  }) => _deleteAspects(
    password: password,
    aspects: const {'account': 'true'},
    context: 'Account deletion failed',
  );

  /// Factory-resets the current Quark, wiping the selected aspects (#1762).
  ///
  /// A different intent from [deleteAccount] and a different surface: this
  /// leaves nothing of anybody's behind, so [database] and [files] are what a
  /// caller is normally here for. [devices] additionally reaches the Quark
  /// data directory on attached external drives, which is why it is never a
  /// default — a drive plugged in for unrelated reasons must not be wiped
  /// because someone accepted a form as it came.
  ///
  /// `account` is not selected: [database] takes the user rows with it, and a
  /// reset that selected nothing but the account would be a deletion wearing a
  /// reset's copy. Passing all three as false is a 400 from the Quark.
  ///
  /// [password] gates it the same way it gates [deleteAccount].
  static Future<DeleteAccountResult> resetQuark({
    required String password,
    required bool database,
    required bool files,
    required bool devices,
  }) => _deleteAspects(
    password: password,
    aspects: {
      'database': database.toString(),
      'files': files.toString(),
      'devices': devices.toString(),
    },
    context: 'Quark reset failed',
  );

  /// Issues the delete with [aspects] selected, and forgets the local session.
  ///
  /// The auth key that stands in for [password] ([AuthSecret]) travels in
  /// the JSON body, never the URL: query strings end up in access and proxy
  /// logs.
  ///
  /// The Quark revokes the session either way, so the token is dropped on
  /// success and the caller routes the user out. Failure keeps it: nothing was
  /// destroyed and the session still works.
  ///
  /// api: DELETE /api/v1/auth/account
  static Future<DeleteAccountResult> _deleteAspects({
    required String password,
    required Map<String, String> aspects,
    required String context,
  }) async {
    final (:authorization, :username) = await _sessionAccount();
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.reconfirm,
    );
    final uri = _baseUri
        .resolve('$apiBasePath/auth/account')
        .replace(queryParameters: aspects);
    final response = await authHttpClientFactory()
        .delete(
          uri,
          headers: {
            'Authorization': ?authorization,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'password': secret.authKey}),
        )
        .timeout(kAuthRequestTimeout);
    // A session the Quark no longer honors is handled the way the rest of the
    // app handles one, rather than as a failure: the token is dropped and the
    // caller routes the user out. Reading it as an error would put the Quark's
    // own "not authenticated" text in front of someone who did nothing wrong
    // and leave them parked on a page they can no longer use.
    if (response.statusCode == 401) {
      await _forgetLocalSession();
      throw const UnauthorizedException();
    }
    // The last active admin cannot delete their account while anyone else
    // still has one (#1909). The Quark refuses with 409 and deletes nothing,
    // so the session stays.
    if (response.statusCode == 409) {
      throw const MessageException(Errors.lastAdmin);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = serverErrorText(response.body, orMessage: true);
      // A wrong password is a 403 like a member asking for a reset, so the
      // Quark's error text is what tells them apart (ErrIncorrectPassword in
      // authutil). Nothing was deleted and the session stays.
      if (response.statusCode == 403 && body == 'incorrect password') {
        throw const MessageException(Errors.incorrectPassword);
      }
      throwApiError(response.statusCode, body, context);
    }
    await _forgetPhotos();
    await _forgetVaultIntegrityPin();
    await _forgetOfflineBooks();
    _forgetDocumentDrafts();
    await _forgetLocalSession();
    await _forgetDevice();
    return DeleteAccountResult(
      filesRetained: _decodeFilesRetained(response.body),
    );
  }

  /// Reads `filesRetained` out of a success body.
  ///
  /// Absent means false: an older Quark that does not report it is one whose
  /// answer cannot support the claim that files were left behind, and the
  /// notice is only worth showing when it is certainly true.
  static bool _decodeFilesRetained(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) return decoded['filesRetained'] as bool? ?? false;
    } catch (_) {
      debugPrint('[auth_service.dart] Unreadable deletion response');
    }
    return false;
  }

  /// Drops the current Quark's session and the username that went with it.
  ///
  /// Only this Quark's. The user may be signed in to others, and those
  /// accounts are still there.
  static Future<void> _forgetLocalSession() async {
    await _forgetVaultBiometricKey();
    await _forgetVaultAutofillCache();
    await _forgetVaultAutofillQuickType();
    final host = AppSettings.instance.activeHost;
    await forgetSessionKeysForHost(host);
    final currentUserId = AppSettings.instance.userId.value;
    if (host != null && currentUserId != null && currentUserId > 0) {
      await ChatCollapsedAreasStore.instance.forget(host, currentUserId);
    }
    await AppSettings.instance.setUsername(null);
    await AppSettings.instance.setSessionToken(null);
  }

  /// Deletes the cached biometric vault key for the account signed in on the
  /// current Quark (#3595), even if [VaultController] was never opened during
  /// this app launch.
  static Future<void> _forgetVaultBiometricKey() => forgetVaultBiometricKey(
    host: AppSettings.instance.activeHost,
    username: AppSettings.instance.username,
  );

  /// Deletes the shared native autofill ciphertext cache for the account
  /// signed in on the current Quark (#3596), even if
  /// `VaultAutofillController` has not run yet.
  static Future<void> _forgetVaultAutofillCache() => forgetVaultAutofillCache(
    host: AppSettings.instance.activeHost,
    username: AppSettings.instance.username,
  );

  /// Clears iOS QuickType login suggestions and resets the opt-in on sign-out
  /// or account deletion (#3599), even if `VaultAutofillQuickTypeController`
  /// has not run yet.
  static Future<void> _forgetVaultAutofillQuickType() =>
      forgetVaultAutofillQuickType();

  /// Deletes the vault integrity head pin for the deleted account (#3617,
  /// #3703). Called only on account deletion or Quark reset — never on
  /// sign-out or `401 Unauthorized`.
  static Future<void> _forgetVaultIntegrityPin() => forgetVaultIntegrityPin(
    host: AppSettings.instance.activeHost,
    username: AppSettings.instance.username,
  );

  /// Deletes the photos this device keeps for the account signed in on the
  /// current Quark (#4221), so they leave the phone with the account. Called
  /// before the username is forgotten, since it names them.
  static Future<void> _forgetPhotos() async {
    final host = AppSettings.instance.activeHost;
    final account = AppSettings.instance.username;
    if (host == null || account == null) return;
    await PhotoDiskCache.forget(host: host, account: account);
  }

  /// Deletes the books kept offline on this device for the account signed in
  /// on the current Quark (#4920), along with its cached reading places.
  static Future<void> _forgetOfflineBooks() async {
    final host = AppSettings.instance.activeHost;
    final account = AppSettings.instance.username;
    if (host == null || account == null) return;
    final offline = BookOfflineController.instance;
    if (offline.started || offline.savedCount > 0) {
      await offline.forgetAccount(host: host, account: account);
    } else {
      await bookOfflineStorage.forget(host: host, account: account);
    }
  }

  /// Erases the unsaved document drafts this device keeps for the account
  /// signed in on the current Quark (#5390). Only a sign-out or a deleted
  /// account comes here: an expired session keeps them, for the same account
  /// to restore once it signs in again. Not awaited: the store takes no more
  /// drafts from here on, and the sign-out must not wait on the disk.
  static void _forgetDocumentDrafts() {
    final host = AppSettings.instance.activeHost;
    final account = AppSettings.instance.username;
    if (host == null || account == null) return;
    unawaited(documentDraftStore.forgetAccount(host, account));
  }

  /// Forgets this phone's remote-access node and its pairing with the
  /// current Quark (#3785). Best effort: a store that cannot be reached must
  /// not stop the sign-out, and the next pairing replaces what is left.
  static Future<void> _forgetDevice() async {
    try {
      await ConnectionController.instance.forgetDevice();
    } catch (error) {
      debugPrint('[auth_service.dart] Could not forget this device: $error');
    }
  }

  /// Fetches whether TOTP two-factor authentication is enabled for the
  /// signed-in account (#1341).
  ///
  /// api: GET /api/v1/auth/totp
  static Future<TotpStatus> getTotpStatus() async {
    final session = await _sessionAccount();
    final response = await authHttpClientFactory()
        .get(
          _baseUri.resolve('$apiBasePath/auth/totp'),
          headers: {'Authorization': ?session.authorization},
        )
        .timeout(kAuthRequestTimeout);
    if (response.statusCode == 401) throw const UnauthorizedException();
    throwUnlessOk(response, 'load two-factor authentication status');
    return _decodeTotpStatus(response.body);
  }

  /// Starts TOTP two-factor authentication enrollment by verifying [password]
  /// and returning the one-time setup secret and `otpauth://` URI (#1341).
  ///
  /// api: POST /api/v1/auth/totp/setup
  static Future<TotpSetupData> setupTotp({required String password}) async {
    final session = await _sessionAccount();
    final secret = await AuthSecret.resolve(
      username: session.username,
      password: password,
      use: AuthSecretUse.reconfirm,
    );
    final response = await authHttpClientFactory()
        .post(
          _baseUri.resolve('$apiBasePath/auth/totp/setup'),
          headers: {
            'Authorization': ?session.authorization,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'password': secret.authKey}),
        )
        .timeout(kAuthRequestTimeout);
    if (response.statusCode == 401) throw const UnauthorizedException();
    if (response.statusCode == 403 &&
        serverErrorText(response.body, orMessage: true) ==
            'incorrect password') {
      throw const MessageException(Errors.wrongCurrentPassword);
    }
    if (response.statusCode == 409) {
      throw const MessageException(Errors.totpAlreadyEnabled);
    }
    throwUnlessOk(response, 'start two-factor setup', serverText: false);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return TotpSetupData(
      secret: body['secret'] as String,
      otpauthUri: body['otpauthUri'] as String,
      issuer: body['issuer'] as String? ?? 'Quark',
      accountName: body['accountName'] as String? ?? session.username,
    );
  }

  /// Verifies the 6-digit [code] from the authenticator app and activates TOTP
  /// two-factor authentication for the signed-in account (#1341).
  ///
  /// api: POST /api/v1/auth/totp/verify
  static Future<TotpStatus> verifyTotp({required String code}) async {
    final session = await _sessionAccount();
    final response = await authHttpClientFactory()
        .post(
          _baseUri.resolve('$apiBasePath/auth/totp/verify'),
          headers: {
            'Authorization': ?session.authorization,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'code': code.trim()}),
        )
        .timeout(kAuthRequestTimeout);
    if (response.statusCode == 401) throw const UnauthorizedException();
    if (response.statusCode == 400) {
      throw const MessageException(Errors.invalidTotpCode);
    }
    if (response.statusCode == 409) {
      throw const MessageException(Errors.totpAlreadyEnabled);
    }
    throwUnlessOk(response, 'verify the authenticator code', serverText: false);
    return _decodeTotpStatus(response.body);
  }

  /// Disables TOTP two-factor authentication after confirming [password] and a
  /// valid 6-digit [code] (#1341).
  ///
  /// api: POST /api/v1/auth/totp/disable
  static Future<TotpStatus> disableTotp({
    required String password,
    required String code,
  }) async {
    final session = await _sessionAccount();
    final secret = await AuthSecret.resolve(
      username: session.username,
      password: password,
      use: AuthSecretUse.reconfirm,
    );
    final response = await authHttpClientFactory()
        .post(
          _baseUri.resolve('$apiBasePath/auth/totp/disable'),
          headers: {
            'Authorization': ?session.authorization,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'password': secret.authKey, 'code': code.trim()}),
        )
        .timeout(kAuthRequestTimeout);
    if (response.statusCode == 401) throw const UnauthorizedException();
    if (response.statusCode == 403) {
      final errorBody = serverErrorText(response.body, orMessage: true);
      if (errorBody == 'incorrect password') {
        throw const MessageException(Errors.wrongCurrentPassword);
      }
      if (errorBody == 'invalid authenticator code') {
        throw const MessageException(Errors.invalidTotpCode);
      }
    }
    if (response.statusCode == 404) {
      throw const MessageException(Errors.totpNotEnabled);
    }
    throwUnlessOk(
      response,
      'disable two-factor authentication',
      serverText: false,
    );
    return _decodeTotpStatus(response.body);
  }

  static TotpStatus _decodeTotpStatus(String rawBody) {
    final body = jsonDecode(rawBody) as Map<String, dynamic>;
    final rawEnabledAt = body['enabledAt'];
    return TotpStatus(
      enabled: body['enabled'] == true,
      enabledAt: rawEnabledAt is String
          ? DateTime.tryParse(rawEnabledAt)
          : null,
    );
  }

  static Never _throwUnauthorizedLogin(String rawBody) {
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is Map) {
        if (decoded['totpRequired'] == true ||
            decoded['code'] == 'totp_required') {
          throw const TotpRequiredException();
        }
        if (decoded['code'] == 'invalid_totp_code') {
          throw const MessageException(Errors.invalidTotpCode);
        }
      }
    } on FormatException {
      // Non-JSON 401 falls through to invalid credentials.
    }
    throw const MessageException(Errors.invalidCredentials);
  }

  /// Throws for a sign-in the Quark refused because of the account's status
  /// rather than its password: a 403 whose `status` is `pending` or
  /// `disabled` (#1908). Mapped by that field, not by the text beside it. Any
  /// other 403 passes on the Quark's own text.
  static Never _throwAccountRefusal(String body, String context) {
    Object? status;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) status = decoded['status'];
    } on FormatException {
      status = null;
    }
    switch (status) {
      case 'pending':
        throw const MessageException(Errors.accountPending);
      case 'disabled':
        throw const MessageException(Errors.accountDisabled);
    }
    throwApiError(403, serverErrorText(body, orMessage: true), context);
  }
}
