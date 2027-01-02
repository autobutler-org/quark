import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/vault_item.dart';
import 'package:quark/models/vault_key.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/utils/error_text.dart';

/// Raised when `POST /api/v1/vault/commit` rejects a stale `expectedCounter`
/// with `409 Conflict` because another device committed first (#3617, #3703).
class VaultCommitConflictException extends ApiException {
  /// Creates a commit conflict carrying the server's [serverCounter] if sent.
  const VaultCommitConflictException({this.serverCounter})
    : super(409, 'commit vault changes');

  /// The counter currently stored on the Quark, when reported in the 409 body.
  final int? serverCounter;
}

/// The signed-in account's own vault under `/api/v1/vault` (#3459): its
/// wrapped vault key and its items.
///
/// Everything here is ciphertext: `VaultController` encrypts and decrypts
/// with `AccountCrypto`, and the Quark only stores what it is sent. Recovery's
/// fetch of the wrapped key, which has no session, is
/// `AuthService.fetchRecoveryVaultKey`.
class VaultService with AuthenticatedService {
  VaultService._();

  /// The one instance, for the [AuthenticatedService] helpers.
  static final VaultService instance = VaultService._();

  /// The account's wrapped vault key, or null when it has no vault yet.
  ///
  /// [sessionToken] is for a session the app has not stored yet: a sign-in
  /// whose recovery phrase is still on screen.
  ///
  /// api: GET /api/v1/vault/key
  static Future<WrappedVaultKey?> fetchKey({String? sessionToken}) async {
    final response = await instance.authenticatedGet(
      _uri('/key'),
      headers: _bearer(sessionToken),
    );
    if (response.statusCode == 404) return null;
    _check(response, 'fetch the vault key');
    return WrappedVaultKey.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Stores [key] as the account's first vault key. The Quark never replaces
  /// one here: a key that already exists is a 409.
  ///
  /// [authKey], the login password's auth key, re-confirms the caller as
  /// `PUT /auth/recovery-key` does: a wrong one is a 403 and nothing is
  /// stored. When [recoveryKey] is set alongside a phrase wrap, the Quark also
  /// confirms it matches the account's recovery key before writing (#3530).
  /// It and [authKey] are the only auth keys sent; [key] holds only wraps.
  ///
  /// api: PUT /api/v1/vault/key
  static Future<void> putKey(
    WrappedVaultKey key,
    String authKey, {
    String? recoveryKey,
    String? sessionToken,
  }) async {
    final response = await instance.authenticatedPut(
      _uri('/key'),
      headers: {..._bearer(sessionToken), 'Content-Type': 'application/json'},
      body: jsonEncode({
        ...key.toJson(),
        'password': authKey,
        'recoveryKey': ?recoveryKey,
      }),
    );
    if (response.statusCode == 403 &&
        serverErrorText(response.body, orMessage: true) ==
            'invalid recovery phrase') {
      throw const MessageException(Errors.wrongRecoveryPhrase);
    }
    _check(response, 'store the vault key');
  }

  /// Deletes the account's vault key and every item: starting over.
  ///
  /// [authKey], the login password's auth key, re-confirms the caller as
  /// [putKey]'s does: a wrong one is a 403 and nothing is deleted, so a
  /// session alone cannot wipe a vault (#3615).
  ///
  /// api: DELETE /api/v1/vault
  static Future<void> deleteVault(String authKey) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve('$apiBasePath/vault'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'password': authKey}),
    );
    _check(response, 'delete the vault');
  }

  /// Every item the account stores.
  ///
  /// api: GET /api/v1/vault/items
  static Future<List<VaultCiphertext>> listItems() async {
    final response = await instance.authenticatedGet(_uri('/items'));
    _check(response, 'list vault items');
    return [
      for (final item in jsonDecode(response.body) as List? ?? const [])
        VaultCiphertext.fromJson(item as Map<String, dynamic>),
    ];
  }

  /// Fetches item [id] along with its current `ETag` response header (#3206).
  ///
  /// api: GET /api/v1/vault/items/{id}
  static Future<VaultCiphertext> fetchItem(int id) async {
    final response = await instance.authenticatedGet(_uri('/items/$id'));
    _check(response, 'fetch vault item $id');
    return VaultCiphertext.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
      etag: response.headers['etag'],
    );
  }

  /// Stores a new item and returns it with its id and `ETag`.
  ///
  /// api: POST /api/v1/vault/items
  static Future<VaultCiphertext> createItem(VaultCiphertext item) async {
    final response = await instance.authenticatedPost(
      _uri('/items'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(item.toJson()),
    );
    _check(response, 'create a vault item');
    return VaultCiphertext.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
      etag: response.headers['etag'],
    );
  }

  /// Replaces item [id]'s ciphertext and returns the stored item with its new
  /// `ETag`. When [ifMatch] is set, sends `If-Match` so a concurrent write
  /// fails with `412 Precondition Failed` instead of overwriting (#3206).
  ///
  /// api: PUT /api/v1/vault/items/{id}
  static Future<VaultCiphertext> updateItem(
    int id,
    VaultCiphertext item, {
    String? ifMatch,
  }) async {
    final response = await instance.authenticatedPut(
      _uri('/items/$id'),
      headers: {
        'Content-Type': 'application/json',
        if (ifMatch != null && ifMatch.isNotEmpty) 'If-Match': ifMatch,
      },
      body: jsonEncode(item.toJson()),
    );
    _check(response, 'update vault item $id');
    return VaultCiphertext.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
      etag: response.headers['etag'],
    );
  }

  /// Deletes item [id].
  ///
  /// api: DELETE /api/v1/vault/items/{id}
  static Future<void> deleteItem(int id) async {
    final response = await instance.authenticatedDelete(_uri('/items/$id'));
    _check(response, 'delete vault item $id');
  }

  /// Reads the account's opaque authenticated manifest, compare-and-swap
  /// counter, and every encrypted item in one snapshot, or returns null when
  /// the account has no vault yet (#3617, #3703).
  ///
  /// api: GET /api/v1/vault/state
  static Future<VaultIntegrityState?> fetchState() async {
    final response = await instance.authenticatedGet(_uri('/state'));
    if (response.statusCode == 404) return null;
    _check(response, 'load your vault');
    return VaultIntegrityState.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Atomically commits item puts and deletes together with an updated
  /// authenticated manifest guarded by `expectedCounter` (#3617, #3703).
  ///
  /// Returns the newly committed counter, or throws
  /// [VaultCommitConflictException] on a `409` compare-and-swap conflict.
  ///
  /// api: POST /api/v1/vault/commit
  static Future<int> commit(VaultIntegrityCommit commit) async {
    final response = await instance.authenticatedPost(
      _uri('/commit'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(commit.toJson()),
    );
    if (response.statusCode == 409) {
      int? counter;
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map && decoded['counter'] is num) {
          counter = (decoded['counter'] as num).toInt();
        }
      } on FormatException {
        counter = null;
      }
      throw VaultCommitConflictException(serverCounter: counter);
    }
    _check(response, 'save changes to your vault');
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return (decoded['counter'] as num).toInt();
  }

  static Map<String, String> _bearer(String? token) =>
      token == null ? const {} : {'Authorization': 'Bearer $token'};

  /// api: none
  static Uri _uri(String suffix) =>
      apiBaseUri.resolve('$apiBasePath/vault$suffix');

  // The Quark's text for a refused vault request is not copy: every status it
  // sends has a sentence of its own in Errors.
  static void _check(http.Response response, String context) =>
      throwUnlessOk(response, context, serverText: false);
}
