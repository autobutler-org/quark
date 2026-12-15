import 'package:flutter/foundation.dart';

import 'grantable_app.dart';

/// What [CreateUserDialog] hands back: the new account's username,
/// password, granted apps, and optional landing app.
@immutable
class CreateUserInput {
  /// Creates the input for a new account named [username].
  const CreateUserInput({
    required this.username,
    required this.password,
    this.apps = GrantableApp.all,
    this.landingApp,
  });

  /// The username, already checked against the Quark's rules.
  final String username;

  /// The initial password, at least 8 characters.
  final String password;

  /// Which grantable apps the new account can open (#4118).
  final Set<GrantableApp> apps;

  /// App the new account opens on by default (#4120), or null for automatic.
  final GrantableApp? landingApp;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CreateUserInput &&
          other.username == username &&
          other.password == password &&
          setEquals(other.apps, apps) &&
          other.landingApp == landingApp;

  @override
  int get hashCode => Object.hash(
    username,
    password,
    Object.hashAllUnordered(apps),
    landingApp,
  );
}
