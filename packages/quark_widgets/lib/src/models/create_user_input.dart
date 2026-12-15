import 'package:flutter/foundation.dart';

import 'grantable_app.dart';

/// What [CreateUserDialog] hands back: the new account's username,
/// password, and granted apps.
@immutable
class CreateUserInput {
  /// Creates the input for a new account named [username].
  const CreateUserInput({
    required this.username,
    required this.password,
    this.apps = GrantableApp.all,
  });

  /// The username, already checked against the Quark's rules.
  final String username;

  /// The initial password, at least 8 characters.
  final String password;

  /// Which grantable apps the new account can open (#4118).
  final Set<GrantableApp> apps;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CreateUserInput &&
          other.username == username &&
          other.password == password &&
          setEquals(other.apps, apps);

  @override
  int get hashCode =>
      Object.hash(username, password, Object.hashAllUnordered(apps));
}
