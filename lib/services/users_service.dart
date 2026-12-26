import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:quark/models/user_account.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The account routes an admin uses, under `/api/v1/admin`, and the
/// access-requests setting. The Quark answers anyone else with 403.
///
/// Also profile pictures and account preferences under `/api/v1/users`, which
/// every signed-in user may call: [avatarUrl], [setAvatar], [removeAvatar],
/// [setMyLandingApp], and [setMyPinnedApps].
///
/// A refusal the Quark explains in its own words, such as "no account has
/// that username", goes through [throwApiError], which passes that text on.
/// Two statuses get the app's copy instead: 403 reads as a permission failure
/// through [Errors], and a 409 on an action guarded by the last-admin rule
/// becomes [Errors.lastAdmin].
class UsersService with AuthenticatedService {
  UsersService._();
  static final UsersService instance = UsersService._();

  /// Every account on the Quark, pending requests included.
  ///
  /// api: GET /api/v1/admin/users
  static Future<List<UserAccount>> list() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/admin/users'),
    );
    _check(response, 'list accounts');
    return (jsonDecode(response.body) as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(UserAccount.fromJson)
        .toList(growable: false);
  }

  /// Makes [username] an admin. Only an active account can be promoted.
  ///
  /// api: PUT /api/v1/admin/promote/{username}
  static Future<void> promote(String username) async {
    final response = await instance.authenticatedPut(
      _accountUri('$apiBasePath/admin/promote', username),
    );
    _check(response, 'promote $username');
  }

  /// Stops [username] being an admin. Refused while they are the last active
  /// admin.
  ///
  /// api: PUT /api/v1/admin/demote/{username}
  static Future<void> demote(String username) async {
    final response = await instance.authenticatedPut(
      _accountUri('$apiBasePath/admin/demote', username),
    );
    _check(response, 'demote $username', lastAdminGuard: true);
  }

  /// Approves the pending request from [username], who can then sign in.
  ///
  /// When [apps] is given, grants only those app ids and customizes the
  /// account; omitted, it follows the default apps (#5132).
  /// Optional [landingApp] sets which granted app they open on (#4120).
  ///
  /// api: PUT /api/v1/admin/approve/{username}
  static Future<void> approve(
    String username, {
    List<String>? apps,
    String? landingApp,
  }) async {
    final hasBody = apps != null || landingApp != null;
    final response = await instance.authenticatedPut(
      _accountUri('$apiBasePath/admin/approve', username),
      headers: hasBody ? const {'Content-Type': 'application/json'} : null,
      body: hasBody
          ? jsonEncode({'apps': ?apps, 'landingApp': ?landingApp})
          : null,
    );
    _check(response, 'approve $username');
  }

  /// Denies the pending request from [username]. The username is free again.
  ///
  /// api: PUT /api/v1/admin/deny/{username}
  static Future<void> deny(String username) async {
    final response = await instance.authenticatedPut(
      _accountUri('$apiBasePath/admin/deny', username),
    );
    _check(response, 'deny $username');
  }

  /// Turns [username]'s account off (#1909): it keeps its files and shares
  /// but cannot sign in, and its sessions end. Refused for your own account,
  /// and while it is the last active admin.
  ///
  /// api: PUT /api/v1/admin/disable/{username}
  static Future<void> disable(String username) async {
    final response = await instance.authenticatedPut(
      _accountUri('$apiBasePath/admin/disable', username),
    );
    _check(response, 'disable $username', lastAdminGuard: true);
  }

  /// Turns [username]'s account back on, with everything it had.
  ///
  /// api: PUT /api/v1/admin/enable/{username}
  static Future<void> enable(String username) async {
    final response = await instance.authenticatedPut(
      _accountUri('$apiBasePath/admin/enable', username),
    );
    _check(response, 'enable $username');
  }

  /// Deletes [username]'s account (#1909). The files it owned stay on the
  /// Quark and become the signed-in admin's. Returns how many owner rows
  /// moved. Refused for your own account, and while it is the last active
  /// admin.
  ///
  /// api: DELETE /api/v1/admin/users/{username}
  static Future<int> delete(String username) async {
    final response = await instance.authenticatedDelete(
      _accountUri('$apiBasePath/admin/users', username),
    );
    _check(response, 'delete $username', lastAdminGuard: true);
    final body = jsonDecode(response.body);
    return body is Map
        ? (body['ownerRowsReassigned'] as num?)?.toInt() ?? 0
        : 0;
  }

  /// Whether the Quark's sign-in page offers to request an account, as
  /// `GET /auth/status` reports it.
  static Future<bool> accessRequestsEnabled() async =>
      (await AuthService.checkStatus()).accessRequestsEnabled;

  /// Turns account requests on or off, and returns the setting the Quark
  /// saved.
  ///
  /// api: PUT /api/v1/settings/access-requests
  static Future<bool> setAccessRequestsEnabled(bool enabled) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/settings/access-requests'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'enabled': enabled}),
    );
    _check(response, 'set access requests');
    final body = jsonDecode(response.body);
    return body is Map ? body['enabled'] as bool? ?? enabled : enabled;
  }

  /// Creates an active account named [username] with the initial [password]
  /// (#1873), sent as the auth key derived from it ([AuthSecret]), and a home at `users/<username>` that only it and the admins
  /// can open. When [apps] is given, grants only those app ids and customizes
  /// the account; omitted, it follows the default apps (#5132). Optional [landingApp] sets which granted app it opens on
  /// (#4120). Returns the new account.
  ///
  /// The account has no recovery phrase until its first sign-in, when the
  /// app there gives it one (#2430). A taken username or an existing home is a
  /// 409 whose text the Quark writes, passed on as is.
  ///
  /// api: POST /api/v1/admin/users
  static Future<UserAccount> create({
    required String username,
    required String password,
    List<String>? apps,
    String? landingApp,
  }) async {
    final secret = await AuthSecret.resolve(
      username: username,
      password: password,
      use: AuthSecretUse.newCredential,
    );
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/admin/users'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': username,
        'authKey': secret.authKey,
        'apps': ?apps,
        'landingApp': ?landingApp,
      }),
    );
    _check(response, 'create $username');
    return UserAccount.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Replaces [username]'s granted apps without altering its admin role (#4118).
  /// When [updateLandingApp] is true, sets `landingApp` (or clears it when
  /// [landingApp] is null) atomically; otherwise leaves the account's existing
  /// landing app choice untouched (#4120). Null [apps] leaves the account's
  /// apps, and whether it follows the default apps, as they are, and changes
  /// only the landing app (#5132). Returns the canonical list of granted app
  /// ids saved by the Quark.
  ///
  /// api: PUT /api/v1/admin/users/{username}/apps
  static Future<List<String>> setApps(
    String username,
    List<String>? apps, {
    bool updateLandingApp = false,
    String? landingApp,
  }) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve(
        '$apiBasePath/admin/users/${Uri.encodeComponent(username)}/apps',
      ),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'apps': ?apps,
        if (updateLandingApp) 'landingApp': landingApp,
      }),
    );
    _check(response, 'update apps for $username');
    final body = jsonDecode(response.body);
    if (body is Map && body['apps'] is List) {
      return List<String>.unmodifiable(
        (body['apps'] as List).whereType<String>(),
      );
    }
    return List<String>.unmodifiable(apps ?? const <String>[]);
  }

  /// Has [username] follow the Quark's default apps again (#5132), giving it
  /// exactly the default apps now and every later change to them.
  ///
  /// api: DELETE /api/v1/admin/users/{username}/apps
  static Future<void> resetApps(String username) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve(
        '$apiBasePath/admin/users/${Uri.encodeComponent(username)}/apps',
      ),
    );
    _check(response, 'reset apps for $username');
  }

  /// The Quark's default apps (#5132): the app ids every account that is not
  /// customized can open.
  ///
  /// api: GET /api/v1/admin/apps/default
  static Future<List<String>> defaultApps() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/admin/apps/default'),
    );
    _check(response, 'read the default apps');
    return _appIds(jsonDecode(response.body));
  }

  /// Replaces the Quark's default apps with [apps] (#5132). Every account
  /// that follows the default can open exactly these from now on. Returns the
  /// canonical list the Quark saved.
  ///
  /// api: PUT /api/v1/admin/apps/default
  static Future<List<String>> setDefaultApps(List<String> apps) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/admin/apps/default'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'apps': apps}),
    );
    _check(response, 'save the default apps');
    return _appIds(jsonDecode(response.body));
  }

  static List<String> _appIds(Object? body) => List<String>.unmodifiable(
    body is Map && body['apps'] is List
        ? (body['apps'] as List).whereType<String>()
        : const <String>[],
  );

  /// Saves which granted app the signed-in account opens on (#4120), or clears
  /// it back to automatic when [appId] is null.
  ///
  /// Not app-gated, so any signed-in account can set or clear its own choice.
  /// Returns the normalized app id stored by the Quark, or null for automatic.
  ///
  /// api: PUT /api/v1/users/me/landing-app
  static Future<String?> setMyLandingApp(String? appId) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/users/me/landing-app'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'landingApp': appId}),
    );
    _check(response, 'save the app Quark opens on');
    final body = jsonDecode(response.body);
    final raw = body is Map ? body['landingApp'] : null;
    final saved = raw is String && raw.isNotEmpty ? raw : null;
    await AppSettings.instance.setLandingApp(saved);
    return saved;
  }

  /// Saves which granted apps the signed-in account pins to the top of the
  /// drawer (#4662), in pin order. Pass an empty list to clear all pins.
  ///
  /// Not app-gated, so any signed-in account can update its own pins. Returns
  /// the normalized ordered app ids stored by the Quark.
  ///
  /// api: PUT /api/v1/users/me/landing-app
  static Future<List<String>> setMyPinnedApps(List<String> appIds) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.resolve('$apiBasePath/users/me/landing-app'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'pinnedApps': appIds}),
    );
    _check(response, 'save your pinned apps');
    final body = jsonDecode(response.body);
    final raw = body is Map ? body['pinnedApps'] : null;
    final saved = raw is List
        ? List<String>.unmodifiable(raw.whereType<String>())
        : List<String>.unmodifiable(appIds);
    await AppSettings.instance.setPinnedApps(saved);
    return saved;
  }

  /// The Quark's limit on a profile picture upload, 10 MiB.
  static const int maxAvatarBytes = 10 << 20;

  /// Where the profile picture of the account [userId] is served, with the
  /// session token in the query so `Image.network` can load it.
  ///
  /// [version] is the picture's `avatarUpdatedAt` (from `/auth/status`, or
  /// [setAvatar]'s return), added as `v` so a changed picture is a new URL and
  /// no image cache serves the old one. A user with no picture is a 404.
  ///
  /// api: GET /api/v1/users/{id}/avatar
  static Uri avatarUrl(int userId, {int? version}) {
    final token = AppSettings.instance.bearerToken;
    return apiBaseUri
        .resolve('$apiBasePath/users/$userId/avatar')
        .replace(
          queryParameters: {
            if (version != null) 'v': '$version',
            if (token != null && token.isNotEmpty) 'token': token,
          },
        );
  }

  /// Uploads [bytes], [length] bytes of an image named [filename], as the
  /// signed-in user's profile picture, streaming it rather than holding it.
  /// The Quark crops it square, resizes it to 256x256 and drops its EXIF.
  /// Returns the new picture's version for [avatarUrl].
  ///
  /// Over [maxAvatarBytes] throws [Errors.avatarTooLarge] without sending
  /// anything. A refusal is an [ApiException] that [Errors.avatar] reads.
  ///
  /// api: PUT /api/v1/users/me/avatar
  static Future<int> setAvatar({
    required Stream<List<int>> bytes,
    required int length,
    required String filename,
  }) async {
    if (length > maxAvatarBytes) {
      throw const MessageException(Errors.avatarTooLarge);
    }
    final request = http.MultipartRequest(
      'PUT',
      apiBaseUri.resolve('$apiBasePath/users/me/avatar'),
    )..files.add(http.MultipartFile('file', bytes, length, filename: filename));
    final response = await http.Response.fromStream(
      await instance.authenticatedSend(request),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'set profile picture');
    }
    final body = jsonDecode(response.body);
    final version = body is Map ? body['avatarUpdatedAt'] : null;
    if (version is! num) {
      throw ApiException(
        response.statusCode,
        'set profile picture: no version',
      );
    }
    AppSettings.instance.avatarUpdatedAt.value = version.toInt();
    return version.toInt();
  }

  /// Removes the signed-in user's profile picture; apps fall back to
  /// initials. Removing a picture that isn't there succeeds.
  ///
  /// api: DELETE /api/v1/users/me/avatar
  static Future<void> removeAvatar() async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.resolve('$apiBasePath/users/me/avatar'),
    );
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'remove profile picture');
    }
    AppSettings.instance.avatarUpdatedAt.value = null;
  }

  /// [path] with [username] as its last segment, encoded.
  static Uri _accountUri(String path, String username) =>
      apiBaseUri.resolve('$path/${Uri.encodeComponent(username)}');

  /// Throws for a refused [response]. [lastAdminGuard] marks a call the Quark
  /// refuses with 409 when it would leave no active admin.
  static void _check(
    http.Response response,
    String context, {
    bool lastAdminGuard = false,
  }) {
    if (response.statusCode == 409 && lastAdminGuard) {
      throw MessageException(Errors.lastAdmin);
    }
    throwUnlessOk(response, context, genericForbidden: true);
  }
}
