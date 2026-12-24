import 'package:flutter/foundation.dart';

/// A pending family-member invitation listed for admins in Settings > People
/// (#4450).
@immutable
class UserInvitation {
  /// Creates a pending invitation record.
  const UserInvitation({
    required this.id,
    required this.username,
    required this.expiresAt,
    required this.createdAt,
    this.apps,
    this.landingApp,
  });

  /// Database identifier, passed to cancel.
  final int id;

  /// Username reserved for the invited person.
  final String username;

  /// Optional custom app list, or null when following the Quark's defaults.
  final List<String>? apps;

  /// Optional landing app id, or null for automatic (Photos by default).
  final String? landingApp;

  /// When this invitation stops working.
  final DateTime expiresAt;

  /// When the admin created this invitation.
  final DateTime createdAt;

  /// Parses one element of `GET /api/v0/admin/invitations`.
  factory UserInvitation.fromJson(Map<String, dynamic> json) {
    final rawApps = json['apps'];
    final rawLanding = json['landingApp'];
    return UserInvitation(
      id: (json['id'] as num).toInt(),
      username: json['username'] as String? ?? '',
      apps: rawApps is List
          ? List<String>.unmodifiable(rawApps.whereType<String>())
          : null,
      landingApp: rawLanding is String && rawLanding.isNotEmpty
          ? rawLanding
          : null,
      expiresAt: DateTime.parse(json['expiresAt'] as String).toUtc(),
      createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
    );
  }
}

/// Returned once by `POST /api/v0/admin/invitations` with the one-time secret
/// [code] and the Quark's home-network connection details (#4450).
@immutable
class CreatedInvitation {
  /// Creates a newly issued invitation payload.
  const CreatedInvitation({
    required this.id,
    required this.username,
    required this.code,
    required this.expiresAt,
    required this.createdAt,
    required this.hosts,
    required this.quarkName,
    this.certificateSha256,
    this.apps,
    this.landingApp,
  });

  /// Database identifier.
  final int id;

  /// Username reserved for the invited person.
  final String username;

  /// One-time secret code shown once to the admin.
  final String code;

  /// When this invitation expires.
  final DateTime expiresAt;

  /// When this invitation was created.
  final DateTime createdAt;

  /// Home-network hosts this Quark answers on, best first.
  final List<String> hosts;

  /// Display name of the Quark.
  final String quarkName;

  /// Lowercase hex SHA-256 of the Quark's TLS certificate, or null on HTTP.
  final String? certificateSha256;

  /// Optional custom app list.
  final List<String>? apps;

  /// Optional landing app id.
  final String? landingApp;

  /// Parses `POST /api/v0/admin/invitations`.
  factory CreatedInvitation.fromJson(Map<String, dynamic> json) {
    final rawApps = json['apps'];
    final rawLanding = json['landingApp'];
    final cert = json['certificateSha256'] as String?;
    return CreatedInvitation(
      id: (json['id'] as num).toInt(),
      username: json['username'] as String? ?? '',
      code: json['code'] as String? ?? '',
      expiresAt: DateTime.parse(json['expiresAt'] as String).toUtc(),
      createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
      hosts: List<String>.unmodifiable(
        (json['hosts'] as List? ?? const []).whereType<String>(),
      ),
      quarkName: json['quarkName'] as String? ?? 'quark',
      certificateSha256: cert != null && cert.isNotEmpty ? cert : null,
      apps: rawApps is List
          ? List<String>.unmodifiable(rawApps.whereType<String>())
          : null,
      landingApp: rawLanding is String && rawLanding.isNotEmpty
          ? rawLanding
          : null,
    );
  }
}

/// Returned by `POST /api/v0/auth/invitations/check` before the invited person
/// chooses a password (#4450).
@immutable
class CheckedInvitation {
  /// Creates a checked invitation summary.
  const CheckedInvitation({
    required this.username,
    required this.quarkName,
    required this.expiresAt,
  });

  /// Invited username.
  final String username;

  /// Name of the Quark being joined.
  final String quarkName;

  /// When the invitation expires.
  final DateTime expiresAt;

  /// Parses `POST /api/v0/auth/invitations/check`.
  factory CheckedInvitation.fromJson(Map<String, dynamic> json) =>
      CheckedInvitation(
        username: json['username'] as String? ?? '',
        quarkName: json['quarkName'] as String? ?? 'quark',
        expiresAt: DateTime.parse(json['expiresAt'] as String).toUtc(),
      );
}

/// Result of `POST /api/v0/auth/invitations/accept` (#4450): the new session
/// token, the recovery phrase generated on this device (shown once before
/// storing the session), and the account's granted apps and opening app.
@immutable
class AcceptedInvitation {
  /// Creates an accepted invitation result.
  const AcceptedInvitation({
    required this.sessionToken,
    required this.username,
    required this.recoveryPhrase,
    required this.apps,
    this.landingApp,
  });

  /// Session token issued for the new account.
  final String sessionToken;

  /// New account's username.
  final String username;

  /// 16-word recovery phrase generated on this device.
  final String recoveryPhrase;

  /// Grantable app ids the account can open.
  final List<String> apps;

  /// Preferred opening app id (defaults to `photos` when Photos is granted).
  final String? landingApp;
}
