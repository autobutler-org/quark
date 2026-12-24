import 'package:flutter/foundation.dart';

import 'grantable_app.dart';

/// Input submitted by an admin from `InviteUserDialog` (#4450).
@immutable
class InviteUserInput {
  /// Creates an invitation input.
  const InviteUserInput({
    required this.username,
    this.apps = GrantableApp.all,
    this.landingApp,
  });

  /// The username reserved for the invited family member.
  final String username;

  /// The grantable apps the invited account will open.
  final Set<GrantableApp> apps;

  /// The app the invited account opens on, or null for automatic (which
  /// defaults to Photos when Photos is granted).
  final GrantableApp? landingApp;
}
