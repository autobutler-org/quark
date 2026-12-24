import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show immutable, listEquals;

/// What a vault item is: a login entry, or a folder entries are filed in.
enum VaultItemKind {
  /// A saved login.
  entry,

  /// A folder. Entries name it by its item id in [VaultItemData.folderId].
  folder,
}

/// How a browser extension decides that a page's URL is an entry's site
/// (#3207), stored in the entry's plaintext as `matchMode`.
enum VaultMatchMode {
  /// The page and the entry share a registrable domain, so
  /// `login.example.com` matches `example.com`. The default.
  baseDomain,

  /// The page's host is the entry's host.
  host,

  /// The page's scheme, host and port are the entry's.
  origin,

  /// The page's URL starts with the entry's URL.
  startsWith,

  /// The entry is never suggested for a page.
  never;

  /// Reads a stored `matchMode`. A missing or unknown one, from an older or
  /// newer client, reads as [baseDomain], so it matches as it always has.
  static VaultMatchMode parse(Object? name) =>
      name is String ? values.asNameMap()[name] ?? baseDomain : baseDomain;
}

/// A name and value the user added to an entry beyond the standard fields.
class VaultCustomField {
  /// Builds a field.
  const VaultCustomField({
    required this.label,
    required this.value,
    this.hidden = false,
  });

  /// What the field is called.
  final String label;

  /// What it holds.
  final String value;

  /// Whether the value is masked until revealed, as a password is.
  final bool hidden;

  /// Reads one field of a decrypted item.
  factory VaultCustomField.fromJson(Map<String, dynamic> json) =>
      VaultCustomField(
        label: json['label'] as String? ?? '',
        value: json['value'] as String? ?? '',
        hidden: json['hidden'] as bool? ?? false,
      );

  /// The field as it is encrypted.
  Map<String, dynamic> toJson() => {
    'label': label,
    'value': value,
    'hidden': hidden,
  };
}

/// A WebAuthn passkey stored inside an encrypted Plaintext Layout 1 entry
/// (#3206).
///
/// The private key is held as unpadded base64url PKCS#8 DER bytes and is
/// encrypted with the rest of the entry; the Quark server never sees relying
/// party IDs, credential IDs, or private keys.
@immutable
class VaultPasskey {
  /// Builds a passkey credential.
  const VaultPasskey({
    required this.rpId,
    this.rpName = '',
    required this.credentialId,
    required this.userHandle,
    this.userName = '',
    this.userDisplayName = '',
    required this.privateKey,
    required this.algorithm,
    this.signCount = 0,
    required this.createdAt,
    this.backupEligible = true,
    this.backupState = true,
  });

  /// Relying party identifier (for example `example.com`).
  final String rpId;

  /// Human-readable relying party display name, when provided.
  final String rpName;

  /// Credential identifier encoded as base64url without padding.
  final String credentialId;

  /// Relying party user handle (`user.id`) encoded as base64url without
  /// padding.
  final String userHandle;

  /// Relying party user name (`user.name`), typically an email or handle.
  final String userName;

  /// Relying party user display name (`user.displayName`).
  final String userDisplayName;

  /// PKCS#8 DER private key encoded as base64url without padding.
  final String privateKey;

  /// COSE algorithm identifier (for example `-7` ES256, `-8` EdDSA,
  /// `-257` RS256).
  final int algorithm;

  /// WebAuthn signature counter. Synced passkeys SHOULD keep this at `0` per
  /// WebAuthn Level 2/3 to avoid cross-device counter desync.
  final int signCount;

  /// Creation timestamp in RFC 3339 UTC format.
  final String createdAt;

  /// WebAuthn `BE` flag: whether the credential is eligible for backup/sync.
  final bool backupEligible;

  /// WebAuthn `BS` flag: whether the credential is currently backed up/synced.
  final bool backupState;

  /// Human-readable label for the COSE [algorithm] identifier.
  String get algorithmLabel => switch (algorithm) {
    -7 => 'ES256',
    -8 => 'EdDSA',
    -35 => 'ES384',
    -36 => 'ES512',
    -37 => 'PS256',
    -38 => 'PS384',
    -39 => 'PS512',
    -257 => 'RS256',
    -258 => 'RS384',
    -259 => 'RS512',
    _ => 'COSE ($algorithm)',
  };

  /// Whether this passkey applies to [queryRpId] per WebAuthn relying-party
  /// scoping: exact host match or a subdomain of [rpId], ignoring case and
  /// trailing dots.
  bool matchesRpId(String queryRpId) {
    final stored = _normalizeRpId(rpId);
    final query = _normalizeRpId(queryRpId);
    if (stored.isEmpty || query.isEmpty) return false;
    return query == stored || query.endsWith('.$stored');
  }

  static String _normalizeRpId(String value) {
    var normalized = value.trim().toLowerCase();
    while (normalized.endsWith('.')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  /// Returns a copy with any supplied fields replaced.
  VaultPasskey copyWith({
    String? rpId,
    String? rpName,
    String? credentialId,
    String? userHandle,
    String? userName,
    String? userDisplayName,
    String? privateKey,
    int? algorithm,
    int? signCount,
    String? createdAt,
    bool? backupEligible,
    bool? backupState,
  }) => VaultPasskey(
    rpId: rpId ?? this.rpId,
    rpName: rpName ?? this.rpName,
    credentialId: credentialId ?? this.credentialId,
    userHandle: userHandle ?? this.userHandle,
    userName: userName ?? this.userName,
    userDisplayName: userDisplayName ?? this.userDisplayName,
    privateKey: privateKey ?? this.privateKey,
    algorithm: algorithm ?? this.algorithm,
    signCount: signCount ?? this.signCount,
    createdAt: createdAt ?? this.createdAt,
    backupEligible: backupEligible ?? this.backupEligible,
    backupState: backupState ?? this.backupState,
  );

  /// Reads a decrypted `passkey` object. Throws a [FormatException] when any
  /// required field is missing or has the wrong type.
  factory VaultPasskey.fromJson(Map<String, dynamic> json) {
    String requireString(String key) {
      final value = json[key];
      if (value is! String || value.isEmpty) {
        throw FormatException('missing or invalid passkey field "$key"');
      }
      return value;
    }

    final rawAlg = json['algorithm'];
    if (rawAlg is! int) {
      throw const FormatException('missing or invalid passkey algorithm');
    }
    final rawSignCount = json['signCount'];
    if (rawSignCount != null && rawSignCount is! int) {
      throw const FormatException('invalid passkey signCount');
    }
    return VaultPasskey(
      rpId: requireString('rpId'),
      rpName: json['rpName'] as String? ?? '',
      credentialId: requireString('credentialId'),
      userHandle: requireString('userHandle'),
      userName: json['userName'] as String? ?? '',
      userDisplayName: json['userDisplayName'] as String? ?? '',
      privateKey: requireString('privateKey'),
      algorithm: rawAlg,
      signCount: rawSignCount as int? ?? 0,
      createdAt: requireString('createdAt'),
      backupEligible: json['backupEligible'] as bool? ?? true,
      backupState: json['backupState'] as bool? ?? true,
    );
  }

  /// The passkey as serialized inside Plaintext Layout 1 JSON.
  Map<String, dynamic> toJson() => {
    'rpId': rpId,
    if (rpName.isNotEmpty) 'rpName': rpName,
    'credentialId': credentialId,
    'userHandle': userHandle,
    if (userName.isNotEmpty) 'userName': userName,
    if (userDisplayName.isNotEmpty) 'userDisplayName': userDisplayName,
    'privateKey': privateKey,
    'algorithm': algorithm,
    'signCount': signCount,
    'createdAt': createdAt,
    'backupEligible': backupEligible,
    'backupState': backupState,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VaultPasskey &&
          rpId == other.rpId &&
          rpName == other.rpName &&
          credentialId == other.credentialId &&
          userHandle == other.userHandle &&
          userName == other.userName &&
          userDisplayName == other.userDisplayName &&
          privateKey == other.privateKey &&
          algorithm == other.algorithm &&
          signCount == other.signCount &&
          createdAt == other.createdAt &&
          backupEligible == other.backupEligible &&
          backupState == other.backupState;

  @override
  int get hashCode => Object.hash(
    rpId,
    rpName,
    credentialId,
    userHandle,
    userName,
    userDisplayName,
    privateKey,
    algorithm,
    signCount,
    createdAt,
    backupEligible,
    backupState,
  );
}

/// An Android application linked to a vault login entry (#3601), identified by
/// both its package name and one or more SHA-256 signing certificate
/// fingerprints.
///
/// Matching always verifies both [packageName] and a valid 64-hex SHA-256
/// digest from [sha256CertFingerprints]; a package name alone never matches so
/// a look-alike app signed by a different key cannot receive a saved login.
@immutable
class VaultAndroidApp {
  /// Builds an Android app link.
  const VaultAndroidApp({
    required this.packageName,
    required this.sha256CertFingerprints,
    this.label = '',
  });

  /// Android application package name (for example `com.example.bank`).
  final String packageName;

  /// One or more APK signing certificate SHA-256 fingerprints (typically
  /// uppercase colon-separated hex as used by Digital Asset Links).
  final List<String> sha256CertFingerprints;

  /// Human-readable application name shown in the vault UI when available.
  final String label;

  /// Plain-words display name: [label] when present, else [packageName].
  String get displayName =>
      label.trim().isNotEmpty ? label.trim() : packageName;

  static final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

  /// Normalizes a SHA-256 certificate fingerprint (colon-separated or plain
  /// hex, any case) to 64 lowercase hex characters, or returns null if invalid.
  static String? normalizeSha256Fingerprint(String raw) {
    final clean = raw.replaceAll(RegExp(r'[:\s]'), '').toLowerCase();
    return _sha256Hex.hasMatch(clean) ? clean : null;
  }

  /// Formats a valid SHA-256 certificate fingerprint as uppercase
  /// colon-separated pairs (`AA:BB:...`), or returns null if invalid.
  static String? formatSha256Fingerprint(String raw) {
    final hex = normalizeSha256Fingerprint(raw);
    if (hex == null) return null;
    final upper = hex.toUpperCase();
    final buffer = StringBuffer();
    for (var i = 0; i < upper.length; i += 2) {
      if (i > 0) buffer.write(':');
      buffer.write(upper.substring(i, i + 2));
    }
    return buffer.toString();
  }

  /// Whether this link matches an installed Android app with [candidatePackage]
  /// and single-signer SHA-256 digest [candidateDigest]. Never matches on
  /// package name alone or when [sha256CertFingerprints] has no valid digest.
  bool matches(String candidatePackage, String candidateDigest) {
    if (packageName.isEmpty || packageName != candidatePackage) return false;
    final normalizedCandidate = normalizeSha256Fingerprint(candidateDigest);
    if (normalizedCandidate == null) return false;
    for (final stored in sha256CertFingerprints) {
      final normalizedStored = normalizeSha256Fingerprint(stored);
      if (normalizedStored != null && normalizedStored == normalizedCandidate) {
        return true;
      }
    }
    return false;
  }

  /// Merges [other] (for the same [packageName]) into this link, preserving
  /// existing fingerprints, adding any new unique fingerprints, and updating
  /// [label] when [other] provides one.
  VaultAndroidApp mergeWith(VaultAndroidApp other) {
    final seen = <String>{};
    final merged = <String>[];
    for (final fp in [
      ...sha256CertFingerprints,
      ...other.sha256CertFingerprints,
    ]) {
      final key = normalizeSha256Fingerprint(fp) ?? fp.trim();
      if (key.isEmpty || !seen.add(key)) continue;
      merged.add(fp);
    }
    return VaultAndroidApp(
      packageName: packageName,
      sha256CertFingerprints: merged,
      label: other.label.trim().isNotEmpty ? other.label.trim() : label,
    );
  }

  /// Reads one Android app link from Plaintext Layout 1 JSON. Throws
  /// [FormatException] if `packageName` is missing or empty.
  factory VaultAndroidApp.fromJson(Map<String, dynamic> json) {
    final rawPackage = json['packageName'];
    if (rawPackage is! String || rawPackage.trim().isEmpty) {
      throw const FormatException('missing or invalid androidApp packageName');
    }
    final rawFingerprints = json['sha256CertFingerprints'];
    final fingerprints = <String>[
      if (rawFingerprints is List)
        for (final entry in rawFingerprints)
          if (entry is String && entry.trim().isNotEmpty) entry.trim(),
    ];
    final rawLabel = json['label'];
    return VaultAndroidApp(
      packageName: rawPackage.trim(),
      sha256CertFingerprints: fingerprints,
      label: rawLabel is String ? rawLabel.trim() : '',
    );
  }

  /// Serializes this link inside Plaintext Layout 1 JSON.
  Map<String, dynamic> toJson() => {
    'packageName': packageName,
    'sha256CertFingerprints': List<String>.of(sha256CertFingerprints),
    if (label.isNotEmpty) 'label': label,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VaultAndroidApp &&
          packageName == other.packageName &&
          label == other.label &&
          listEquals(sha256CertFingerprints, other.sha256CertFingerprints);

  @override
  int get hashCode =>
      Object.hash(packageName, label, Object.hashAll(sha256CertFingerprints));
}

/// Everything one vault item holds, which is all encrypted on the client
/// (#3461): the Quark stores only the ciphertext of [toJson], and sees
/// neither the kind, the name, the folder nor any secret.
///
/// The JSON is the plaintext layout [formatVersion] names. Fields that are
/// empty are left out, and a missing field reads as empty, so a field added
/// later reads from an older item without a new version. Unrecognized keys
/// from newer clients are kept in [unknownFields] and written back unchanged.
class VaultItemData {
  /// Builds an item.
  const VaultItemData({
    required this.kind,
    required this.name,
    this.url = '',
    this.username = '',
    this.password = '',
    this.notes = '',
    this.totpSecret = '',
    this.customFields = const [],
    this.folderId,
    this.matchMode = VaultMatchMode.baseDomain,
    this.passkey,
    this.androidApps = const [],
    this.unknownFields = const {},
  });

  /// A folder named [name].
  const VaultItemData.folder(this.name)
    : kind = VaultItemKind.folder,
      url = '',
      username = '',
      password = '',
      notes = '',
      totpSecret = '',
      customFields = const [],
      folderId = null,
      matchMode = VaultMatchMode.baseDomain,
      passkey = null,
      androidApps = const [],
      unknownFields = const {};

  /// The plaintext layout this class reads and writes, sent beside the
  /// ciphertext as `formatVersion` and bound into it as additional data.
  static const int formatVersion = 1;

  static const Set<String> _knownKeys = {
    'kind',
    'name',
    'url',
    'username',
    'password',
    'notes',
    'totpSecret',
    'customFields',
    'folderId',
    'matchMode',
    'passkey',
    'androidApps',
  };

  /// Entry or folder.
  final VaultItemKind kind;

  /// What the list shows.
  final String name;

  /// The site the login is for, as typed.
  final String url;

  /// The login's username or email.
  final String username;

  /// The login's password.
  final String password;

  /// Free text.
  final String notes;

  /// The base32 TOTP seed, when the login has two-factor codes.
  final String totpSecret;

  /// Extra fields.
  final List<VaultCustomField> customFields;

  /// The item id of the folder this is filed in, or null for none. A folder
  /// that has since been deleted reads as none.
  final int? folderId;

  /// How the browser extension matches [url] against a page. Left out of the
  /// plaintext when it is the default, so an entry that never set one is
  /// stored as it was before the field existed.
  final VaultMatchMode matchMode;

  /// Optional WebAuthn passkey stored on this entry (#3206). Left out of the
  /// plaintext when null so entries without passkeys remain byte-compatible.
  final VaultPasskey? passkey;

  /// Native Android apps explicitly linked to this entry (#3601), each pinned
  /// by package name and signing certificate SHA-256 fingerprint(s). Left out
  /// of the plaintext when empty so entries without links remain
  /// byte-compatible.
  final List<VaultAndroidApp> androidApps;

  /// Unrecognized top-level keys from newer clients or extensions, preserved
  /// across edits (#3601).
  final Map<String, dynamic> unknownFields;

  /// Whether this item holds a WebAuthn passkey.
  bool get hasPasskey => passkey != null;

  /// Returns a copy with any supplied fields replaced, keeping all others
  /// (including [androidApps], [passkey], [customFields], [matchMode], and
  /// [unknownFields]).
  VaultItemData copyWith({
    VaultItemKind? kind,
    String? name,
    String? url,
    String? username,
    String? password,
    String? notes,
    String? totpSecret,
    List<VaultCustomField>? customFields,
    int? folderId,
    bool clearFolder = false,
    VaultMatchMode? matchMode,
    VaultPasskey? passkey,
    bool clearPasskey = false,
    List<VaultAndroidApp>? androidApps,
    Map<String, dynamic>? unknownFields,
  }) => VaultItemData(
    kind: kind ?? this.kind,
    name: name ?? this.name,
    url: url ?? this.url,
    username: username ?? this.username,
    password: password ?? this.password,
    notes: notes ?? this.notes,
    totpSecret: totpSecret ?? this.totpSecret,
    customFields: customFields ?? this.customFields,
    folderId: clearFolder ? null : (folderId ?? this.folderId),
    matchMode: matchMode ?? this.matchMode,
    passkey: clearPasskey ? null : (passkey ?? this.passkey),
    androidApps: androidApps ?? this.androidApps,
    unknownFields: unknownFields ?? this.unknownFields,
  );

  /// [url]'s host, lowercased, or empty when it has none. A URL typed with
  /// no scheme (`example.com/login`) is read as https.
  String get urlHost => hostOf(url);

  /// The lowercased host of [url], reading a URL with no scheme as https;
  /// empty when there is none.
  static String hostOf(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return '';
    final withScheme = trimmed.contains('://') ? trimmed : 'https://$trimmed';
    final host = Uri.tryParse(withScheme)?.host ?? '';
    // Dart percent-encodes what no host may hold, such as a space.
    return host.contains('%') ? '' : host.toLowerCase();
  }

  /// Reads a decrypted item. An unknown `kind` throws a [FormatException]:
  /// it is from a newer app, and guessing would lose what it holds.
  factory VaultItemData.fromJson(Map<String, dynamic> json) {
    final kindName = json['kind'] as String? ?? VaultItemKind.entry.name;
    final kind =
        VaultItemKind.values.asNameMap()[kindName] ??
        (throw FormatException('unknown vault item kind', kindName));
    final parsedApps = <VaultAndroidApp>[];
    if (json['androidApps'] case final List rawApps) {
      for (final raw in rawApps) {
        if (raw is! Map) continue;
        try {
          parsedApps.add(
            VaultAndroidApp.fromJson(Map<String, dynamic>.from(raw)),
          );
        } on FormatException {
          // Skip malformed entries so one bad link never hides the login.
        }
      }
    }
    final unknown = <String, dynamic>{
      for (final entry in json.entries)
        if (!_knownKeys.contains(entry.key)) entry.key: entry.value,
    };
    return VaultItemData(
      kind: kind,
      name: json['name'] as String? ?? '',
      url: json['url'] as String? ?? '',
      username: json['username'] as String? ?? '',
      password: json['password'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
      totpSecret: json['totpSecret'] as String? ?? '',
      customFields: [
        for (final field in json['customFields'] as List? ?? const [])
          VaultCustomField.fromJson(field as Map<String, dynamic>),
      ],
      folderId: (json['folderId'] as num?)?.toInt(),
      matchMode: VaultMatchMode.parse(json['matchMode']),
      passkey: json['passkey'] is Map
          ? VaultPasskey.fromJson(
              Map<String, dynamic>.from(json['passkey'] as Map),
            )
          : null,
      androidApps: parsedApps,
      unknownFields: unknown,
    );
  }

  /// The item as it is encrypted.
  Map<String, dynamic> toJson() => {
    ...unknownFields,
    'kind': kind.name,
    'name': name,
    if (url.isNotEmpty) 'url': url,
    if (username.isNotEmpty) 'username': username,
    if (password.isNotEmpty) 'password': password,
    if (notes.isNotEmpty) 'notes': notes,
    if (totpSecret.isNotEmpty) 'totpSecret': totpSecret,
    if (customFields.isNotEmpty)
      'customFields': [for (final field in customFields) field.toJson()],
    'folderId': ?folderId,
    if (matchMode != VaultMatchMode.baseDomain) 'matchMode': matchMode.name,
    if (passkey != null) 'passkey': passkey!.toJson(),
    if (androidApps.isNotEmpty)
      'androidApps': [for (final app in androidApps) app.toJson()],
  };

  /// [toJson] as the UTF-8 bytes that are encrypted.
  Uint8List encode() => utf8.encode(jsonEncode(toJson()));

  /// Reads what [encode] produced.
  static VaultItemData decode(Uint8List plaintext) => VaultItemData.fromJson(
    jsonDecode(utf8.decode(plaintext)) as Map<String, dynamic>,
  );
}

/// A decrypted item and the id the Quark stores its ciphertext under.
class VaultItem {
  /// Pairs an id with what it holds.
  const VaultItem({required this.id, required this.data, this.etag});

  /// The Quark's id for the item.
  final int id;

  /// What the item holds.
  final VaultItemData data;

  /// The strong `ETag` last observed for this item from `GET /items/{id}`,
  /// `POST /items`, or `PUT /items/{id}`, when known (#3206).
  final String? etag;
}

/// One item as the Quark stores it (`/api/v0/vault/items`): ciphertext, its
/// nonce and the plaintext layout's version. Nothing else about the item
/// leaves the client.
class VaultCiphertext {
  /// Builds the stored form.
  const VaultCiphertext({
    this.id = 0,
    required this.ciphertext,
    required this.nonce,
    this.formatVersion = VaultItemData.formatVersion,
    this.etag,
  });

  /// The Quark's id; 0 for an item not stored yet.
  final int id;

  /// XChaCha20-Poly1305 of the item's plaintext.
  final Uint8List ciphertext;

  /// Its 24-byte nonce.
  final Uint8List nonce;

  /// The plaintext layout, bound into [ciphertext] as additional data.
  final int formatVersion;

  /// The strong `ETag` response header for this item revision, when present.
  final String? etag;

  /// Reads one item of `GET /api/v0/vault/items` and the item routes.
  factory VaultCiphertext.fromJson(Map<String, dynamic> json, {String? etag}) =>
      VaultCiphertext(
        id: (json['id'] as num).toInt(),
        ciphertext: base64Decode(json['ciphertext'] as String),
        nonce: base64Decode(json['nonce'] as String),
        formatVersion: (json['formatVersion'] as num).toInt(),
        etag: etag,
      );

  /// The body of `POST /api/v0/vault/items` and `PUT /api/v0/vault/items/:id`.
  Map<String, dynamic> toJson() => {
    'ciphertext': base64Encode(ciphertext),
    'nonce': base64Encode(nonce),
    'formatVersion': formatVersion,
  };
}
