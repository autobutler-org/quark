// cspell:ignore opds OPDS KOReader Kobo PocketBook
import 'package:flutter/foundation.dart';

/// One active reading-app device password returned by
/// `GET /api/v1/auth/device-passwords` (#4921).
@immutable
class OpdsDevicePassword {
  /// Creates a device password metadata record.
  const OpdsDevicePassword({
    required this.id,
    required this.label,
    required this.scope,
    required this.prefix,
    required this.createdAt,
    this.lastUsedAt,
  });

  /// Decodes one JSON entry from `/api/v1/auth/device-passwords`.
  factory OpdsDevicePassword.fromJson(Map<String, dynamic> json) {
    final lastUsedRaw = json['lastUsedAt'] as String?;
    return OpdsDevicePassword(
      id: (json['id'] as num).toInt(),
      label: json['label'] as String? ?? '',
      scope: json['scope'] as String? ?? '',
      prefix: json['prefix'] as String? ?? '',
      createdAt: DateTime.parse(json['createdAt'] as String),
      lastUsedAt: lastUsedRaw == null || lastUsedRaw.isEmpty
          ? null
          : DateTime.parse(lastUsedRaw),
    );
  }

  /// Numeric database ID used for revoking this credential.
  final int id;

  /// Friendly name chosen by the user, such as `"Kindle Paperwhite"`.
  final String label;

  /// Protocol scope, such as `"books:opds"`.
  final String scope;

  /// First four characters of the generated password for identification only.
  final String prefix;

  /// When this credential was created.
  final DateTime createdAt;

  /// Most recent time this credential authenticated an OPDS request, or null
  /// if never used.
  final DateTime? lastUsedAt;
}

/// One-time response returned by `POST /api/v1/auth/device-passwords` (#4921).
@immutable
class OpdsCreatedDevicePassword {
  /// Creates a newly minted device password result.
  const OpdsCreatedDevicePassword({
    required this.device,
    required this.password,
  });

  /// Decodes the JSON response from `POST /api/v1/auth/device-passwords`.
  factory OpdsCreatedDevicePassword.fromJson(Map<String, dynamic> json) {
    return OpdsCreatedDevicePassword(
      device: OpdsDevicePassword.fromJson(json),
      password: json['password'] as String,
    );
  }

  /// Metadata of the created device password.
  final OpdsDevicePassword device;

  /// One-time formatted Crockford Base32 secret shown once to the user.
  final String password;
}

/// One copyable OPDS catalog address returned by `GET /api/v1/opds/info`.
@immutable
class OpdsCatalogAddress {
  /// Creates a catalog address entry.
  const OpdsCatalogAddress({
    required this.kind,
    required this.label,
    required this.url,
  });

  /// Decodes one entry from `SetupInfo.addresses`.
  factory OpdsCatalogAddress.fromJson(Map<String, dynamic> json) {
    return OpdsCatalogAddress(
      kind: json['kind'] as String? ?? 'local',
      label: json['label'] as String? ?? 'Home Wi-Fi',
      url: json['url'] as String? ?? '',
    );
  }

  /// `"local"` (.local mDNS), `"lan"` (private IP fallback), or `"remote"`.
  final String kind;

  /// Human-readable network label.
  final String label;

  /// Full catalog URL such as `"https://quark.local/opds"`.
  final String url;
}

/// Plain-language setup instructions for one reading app returned by
/// `GET /api/v1/opds/info`.
@immutable
class OpdsSetupGuide {
  /// Creates a reading-app setup guide.
  const OpdsSetupGuide({required this.client, required this.steps});

  /// Decodes one entry from `SetupInfo.guides`.
  factory OpdsSetupGuide.fromJson(Map<String, dynamic> json) {
    return OpdsSetupGuide(
      client: json['client'] as String? ?? '',
      steps: json['steps'] as String? ?? '',
    );
  }

  /// Reading app or device name (e.g. `"KOReader"`, `"Moon+ Reader"`, `"Kobo"`).
  final String client;

  /// Plain-language instructions for adding Quark in [client].
  final String steps;
}

/// Catalog setup details returned by `GET /api/v1/opds/info` (#4921).
@immutable
class OpdsSetupInfo {
  /// Creates an OPDS setup info payload.
  const OpdsSetupInfo({
    required this.catalogPath,
    required this.scope,
    required this.username,
    required this.addresses,
    required this.guides,
    required this.tlsNote,
  });

  /// Decodes the JSON response from `GET /api/v1/opds/info`.
  factory OpdsSetupInfo.fromJson(Map<String, dynamic> json) {
    return OpdsSetupInfo(
      catalogPath: json['catalogPath'] as String? ?? '/opds',
      scope: json['scope'] as String? ?? 'books:opds',
      username: json['username'] as String? ?? '',
      addresses: (json['addresses'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(OpdsCatalogAddress.fromJson)
          .where((a) => a.url.isNotEmpty)
          .toList(growable: false),
      guides: (json['guides'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(OpdsSetupGuide.fromJson)
          .where((g) => g.client.isNotEmpty && g.steps.isNotEmpty)
          .toList(growable: false),
      tlsNote: json['tlsNote'] as String? ?? '',
    );
  }

  /// Catalog mount path (`"/opds"`).
  final String catalogPath;

  /// Device password scope required by OPDS (`"books:opds"`).
  final String scope;

  /// Account username entered into the reading app.
  final String username;

  /// Copyable Home Wi-Fi, LAN IP fallback, and Remote access URLs.
  final List<OpdsCatalogAddress> addresses;

  /// Plain-language setup guides for KOReader, Moon+ Reader, Kobo, and others.
  final List<OpdsSetupGuide> guides;

  /// Plain-language TLS certificate compatibility note.
  final String tlsNote;
}
