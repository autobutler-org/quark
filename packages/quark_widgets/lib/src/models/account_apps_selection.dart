import 'package:flutter/foundation.dart';

import 'grantable_app.dart';

/// What `AccountAppsDialog` hands back: the granted [apps] and the
/// account's opening app choice (#4120).
///
/// When [landingAppChanged] is false, the admin left the opening-app selector
/// untouched, so editing an existing account omits `landingApp` and keeps
/// any previously saved choice (even if its app was temporarily revoked).
@immutable
class AccountAppsSelection {
  /// Creates a confirmed app-grant and opening-app selection.
  const AccountAppsSelection({
    required this.apps,
    this.landingApp,
    this.landingAppChanged = false,
  });

  /// Grantable apps enabled for the account.
  final Set<GrantableApp> apps;

  /// Opening app selected in the dialog, or null for automatic.
  final GrantableApp? landingApp;

  /// Whether the admin explicitly changed the opening-app choice in this
  /// dialog session.
  final bool landingAppChanged;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AccountAppsSelection &&
          setEquals(other.apps, apps) &&
          other.landingApp == landingApp &&
          other.landingAppChanged == landingAppChanged;

  @override
  int get hashCode =>
      Object.hash(Object.hashAllUnordered(apps), landingApp, landingAppChanged);
}
