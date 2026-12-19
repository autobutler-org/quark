import 'package:flutter/foundation.dart';

import 'grantable_app.dart';

/// Where an account stands on the Quark.
enum UserAccountStatus {
  /// Someone asked for the account and no admin has approved it yet.
  pending,

  /// The account can sign in.
  active,

  /// An admin turned the account off. It keeps its files but cannot sign in.
  disabled,
}

/// One account as the user widgets need it: a name, whether it is an admin,
/// its status, whether its recovery phrase is short, its granted apps,
/// whether those follow the Quark's default apps, and its chosen landing app.
///
/// The package's own view of an account, so no widget imports the app's
/// model. Controllers map their account type into this at the edge, and
/// callbacks come back out with the [username].
@immutable
class UserAccountItem {
  /// Creates an account row value.
  const UserAccountItem({
    required this.username,
    this.isAdmin = false,
    this.status = UserAccountStatus.active,
    this.shortRecoveryPhrase = false,
    this.apps = GrantableApp.all,
    this.appsCustomized = false,
    this.landingApp,
  });

  /// The account's username, unique on the Quark, and what callbacks carry.
  final String username;

  /// Whether the account is an admin.
  final bool isAdmin;

  /// Whether the account is waiting for approval, active, or turned off.
  final UserAccountStatus status;

  /// Whether the account still holds a recovery phrase too short to keep, so
  /// an admin can see who has yet to make a new one.
  final bool shortRecoveryPhrase;

  /// Grantable apps this account can open (#4118).
  final Set<GrantableApp> apps;

  /// Whether an admin gave this account its own [apps] (#5132). False while
  /// it follows the Quark's default apps.
  final bool appsCustomized;

  /// App this account opens on by default (#4120), or null for automatic.
  final GrantableApp? landingApp;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is UserAccountItem &&
          other.username == username &&
          other.isAdmin == isAdmin &&
          other.status == status &&
          other.shortRecoveryPhrase == shortRecoveryPhrase &&
          setEquals(other.apps, apps) &&
          other.appsCustomized == appsCustomized &&
          other.landingApp == landingApp;

  @override
  int get hashCode => Object.hash(
    username,
    isAdmin,
    status,
    shortRecoveryPhrase,
    Object.hashAllUnordered(apps),
    appsCustomized,
    landingApp,
  );
}
