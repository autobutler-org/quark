import 'package:quark_widgets/quark_widgets.dart' show GrantableApp;

/// One account on the Quark, as `GET /api/v0/admin/users` lists it.
class UserAccount {
  const UserAccount({
    required this.id,
    required this.username,
    this.isAdmin = false,
    this.status = UserAccount.active,
    this.createdAt,
    this.shortRecoveryPhrase = false,
    this.apps = GrantableApp.allIds,
    this.appsCustomized = false,
    this.landingApp,
    this.pinnedApps = const [],
  });

  /// [status] of an account someone requested and no admin has approved.
  static const pending = 'pending';

  /// [status] of an account that can sign in.
  static const active = 'active';

  /// [status] of an account an admin turned off.
  static const disabled = 'disabled';

  final int id;
  final String username;
  final bool isAdmin;

  /// [pending], [active] or [disabled].
  final String status;

  /// When the account was created. Null when the Quark did not say.
  final DateTime? createdAt;

  /// Whether the account still holds a recovery phrase shorter than 16 words,
  /// or one of unknown length from before #3183, and should make a new one.
  /// False when the account has no recovery key.
  final bool shortRecoveryPhrase;

  /// Grantable app ids this account can open (#4118). Defaults to all
  /// grantable apps when an older Quark omits `apps`.
  final List<String> apps;

  /// Whether an admin gave this account its own [apps] (#5132). False while
  /// it follows the Quark's default apps, and when an older Quark omits
  /// `appsCustomized`.
  final bool appsCustomized;

  /// Chosen opening app id (#4120), or null for automatic.
  final String? landingApp;

  /// Ordered grantable app ids pinned to the top of the drawer (#4662).
  final List<String> pinnedApps;

  factory UserAccount.fromJson(Map<String, dynamic> json) {
    final rawApps = json['apps'];
    final apps = rawApps is List
        ? List<String>.unmodifiable(rawApps.whereType<String>())
        : GrantableApp.allIds;
    final rawLandingApp = json['landingApp'];
    final rawPinnedApps = json['pinnedApps'];
    final pinnedApps = rawPinnedApps is List
        ? List<String>.unmodifiable(rawPinnedApps.whereType<String>())
        : const <String>[];
    return UserAccount(
      id: (json['id'] as num?)?.toInt() ?? 0,
      username: json['username'] as String? ?? '',
      isAdmin: json['isAdmin'] as bool? ?? false,
      status: json['status'] as String? ?? active,
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
      shortRecoveryPhrase: json['shortRecoveryPhrase'] as bool? ?? false,
      apps: apps,
      appsCustomized: json['appsCustomized'] as bool? ?? false,
      landingApp: rawLandingApp is String && rawLandingApp.isNotEmpty
          ? rawLandingApp
          : null,
      pinnedApps: pinnedApps,
    );
  }
}
