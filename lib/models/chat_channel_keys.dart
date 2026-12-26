import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A channel's key versions and the signed-in account's grants of them, from
/// `GET /api/v1/chat/channels/:id/keys` (#2417).
class ChatChannelKeys {
  /// Builds the state explicitly; tests use it.
  const ChatChannelKeys({
    required this.currentVersion,
    required this.versions,
    required this.grants,
    required this.rotationNeeded,
  });

  /// The newest version, 0 before any exists.
  final int currentVersion;

  /// Every version, oldest first.
  final List<int> versions;

  /// This account's grants, one per version it has been given.
  final List<ChatKeyGrant> grants;

  /// Someone outside the channel holds [currentVersion], so the next member
  /// online creates a new one.
  final bool rotationNeeded;

  /// These keys as [ChatChannelKeys.fromJson] reads them, for the on-device
  /// read cache (#5430). The grants stay sealed.
  Map<String, dynamic> toJson() => {
    'currentVersion': currentVersion,
    'versions': [
      for (final v in versions) {'version': v},
    ],
    'grants': [for (final g in grants) g.toJson()],
    'rotationNeeded': rotationNeeded,
  };

  /// Reads the route's JSON.
  factory ChatChannelKeys.fromJson(Map<String, dynamic> json) =>
      ChatChannelKeys(
        currentVersion: (json['currentVersion'] as num).toInt(),
        versions: [
          for (final v in json['versions'] as List? ?? const [])
            ((v as Map)['version'] as num).toInt(),
        ],
        grants: [
          for (final g in json['grants'] as List? ?? const [])
            ChatKeyGrant.fromJson(g as Map<String, dynamic>),
        ],
        rotationNeeded: json['rotationNeeded'] as bool? ?? false,
      );
}

/// One version of a channel key sealed to one member and signed by whoever
/// granted it.
class ChatKeyGrant {
  /// Builds a grant explicitly; tests use it.
  const ChatKeyGrant({
    required this.version,
    required this.userId,
    required this.sealedKey,
    required this.grantedBy,
    required this.granterSignKey,
    required this.signature,
  });

  /// The key version.
  final int version;

  /// The recipient.
  final int userId;

  /// The channel key sealed to the recipient's X-Wing key
  /// (`ChatCrypto.seal`).
  final Uint8List sealedKey;

  /// The granter, 0 once that account is deleted.
  final int grantedBy;

  /// The granter's published Ed25519 key when the grant was uploaded.
  final Uint8List granterSignKey;

  /// The granter's signature over `ChatCrypto.grantMessage`.
  final Uint8List signature;

  /// This grant as [ChatKeyGrant.fromJson] reads it.
  Map<String, dynamic> toJson() => {
    'version': version,
    'userId': userId,
    'sealedKey': base64Encode(sealedKey),
    'grantedBy': grantedBy,
    'granterSignKey': base64Encode(granterSignKey),
    'signature': base64Encode(signature),
  };

  /// Reads one grant.
  factory ChatKeyGrant.fromJson(Map<String, dynamic> json) => ChatKeyGrant(
    version: (json['version'] as num).toInt(),
    userId: (json['userId'] as num).toInt(),
    sealedKey: base64Decode(json['sealedKey'] as String),
    grantedBy: (json['grantedBy'] as num?)?.toInt() ?? 0,
    granterSignKey: base64Decode(json['granterSignKey'] as String),
    signature: base64Decode(json['signature'] as String),
  );
}

/// What `GET /api/v1/chat/channels/:id/keys/pending` answers: the grants this
/// account holds the key to fill.
class ChatPendingGrants {
  /// Builds the answer explicitly; tests use it.
  const ChatPendingGrants({
    required this.pending,
    required this.currentVersion,
    required this.rotationNeeded,
  });

  /// Members missing a version this account holds.
  final List<ChatPendingGrant> pending;

  /// The newest version, 0 before any.
  final int currentVersion;

  /// As [ChatChannelKeys.rotationNeeded].
  final bool rotationNeeded;

  /// Reads the route's JSON.
  factory ChatPendingGrants.fromJson(Map<String, dynamic> json) =>
      ChatPendingGrants(
        pending: [
          for (final p in json['pending'] as List? ?? const [])
            ChatPendingGrant.fromJson(p as Map<String, dynamic>),
        ],
        currentVersion: (json['currentVersion'] as num).toInt(),
        rotationNeeded: json['rotationNeeded'] as bool? ?? false,
      );
}

/// A member missing one version of a channel key.
class ChatPendingGrant {
  /// Builds one explicitly; tests use it.
  const ChatPendingGrant({
    required this.version,
    required this.userId,
    required this.kemPublicKey,
  });

  /// The version they lack.
  final int version;

  /// The member.
  final int userId;

  /// Their X-Wing key, to seal the channel key to (#5244). Null from a Quark
  /// older than #5244, which can't take an X-Wing grant anyway.
  final Uint8List? kemPublicKey;

  /// Reads one entry.
  factory ChatPendingGrant.fromJson(Map<String, dynamic> json) =>
      ChatPendingGrant(
        version: (json['version'] as num).toInt(),
        userId: (json['userId'] as num).toInt(),
        kemPublicKey: switch (json['kemPublicKey']) {
          final String k => base64Decode(k),
          _ => null,
        },
      );
}

/// A grant this client sealed and signed, for `POST .../keys/grants`.
class ChatGrantUpload {
  /// Pairs the recipient with the sealed key and signature.
  const ChatGrantUpload({
    required this.version,
    required this.userId,
    required this.sealedKey,
    required this.signature,
  });

  /// The key version.
  final int version;

  /// The recipient.
  final int userId;

  /// The key sealed to the recipient.
  final Uint8List sealedKey;

  /// This account's signature over `ChatCrypto.grantMessage`.
  final Uint8List signature;

  /// The upload's JSON.
  Map<String, dynamic> toJson() => {
    'version': version,
    'userId': userId,
    'sealedKey': base64Encode(sealedKey),
    'signature': base64Encode(signature),
  };
}

/// A membership or key change in a channel, shown as a system line (#2417).
///
/// The Quark writes [payload]; the actor's client signs it afterward. One
/// without a [signature] is shown as unverified.
class ChatChannelEvent {
  /// Builds an event explicitly; tests use it.
  const ChatChannelEvent({
    required this.id,
    required this.channelId,
    required this.kind,
    required this.actorId,
    required this.payload,
    required this.createdAt,
    this.signature,
    this.signerSignKey,
  });

  /// The kind the Quark records when an account or group gets a set of
  /// permissions.
  static const memberSet = 'member_set';

  /// The kind for a row removed, leaving included (actor is the member).
  static const memberRemoved = 'member_removed';

  /// The kind for a new key version.
  static const keyCreated = 'key_created';

  /// The kind for a change to how many days messages are kept (#4361),
  /// whose payload is `{"days"}`, 0 for forever.
  static const retentionSet = 'retention_set';

  /// Increasing within the Quark.
  final int id;

  /// The channel it happened in.
  final int channelId;

  /// [memberSet], [memberRemoved], [keyCreated] or [retentionSet].
  final String kind;

  /// Who did it, 0 once that account is deleted.
  final int actorId;

  /// The JSON the signature covers, byte for byte: `{"userId"|"groupId",
  /// "name", "permissions"}` for a member change, `{"version"}` for a key,
  /// `{"days"}` for auto-delete.
  final String payload;

  /// When the Quark recorded it.
  final DateTime createdAt;

  /// The actor's signature over `ChatCrypto.eventMessage`, null until signed.
  final Uint8List? signature;

  /// The actor's published Ed25519 key when they signed.
  final Uint8List? signerSignKey;

  /// [payload], decoded.
  Map<String, dynamic> get data => jsonDecode(payload) as Map<String, dynamic>;

  /// Whether this records giving account [userId] or group [groupId]
  /// [permissions], or removing its row when [permissions] is null: what a
  /// client checks before signing the event a member change returned.
  bool describesMemberChange({
    int? userId,
    int? groupId,
    Set<ChatPermission>? permissions,
  }) {
    if (kind != (permissions == null ? memberRemoved : memberSet)) {
      return false;
    }
    final Map<String, dynamic> d;
    try {
      d = data;
    } on Object {
      return false;
    }
    final recorded = d['permissions'];
    return (d['userId'] as num?)?.toInt() == userId &&
        (d['groupId'] as num?)?.toInt() == groupId &&
        (permissions == null
            ? recorded == null
            : setEquals(chatPermissionsFromJson(recorded), permissions));
  }

  /// Whether this records setting auto-delete to [days], 0 for off: what a
  /// client checks before signing the event the change returned.
  bool describesRetention(int days) {
    if (kind != retentionSet) return false;
    try {
      return (data['days'] as num?)?.toInt() == days;
    } on Object {
      return false;
    }
  }

  /// This event as [ChatChannelEvent.fromJson] reads it.
  Map<String, dynamic> toJson() => {
    'id': id,
    'channelId': channelId,
    'kind': kind,
    'actorId': actorId,
    'payload': payload,
    'createdAt': createdAt.toUtc().toIso8601String(),
    if (signature case final signature?) 'signature': base64Encode(signature),
    if (signerSignKey case final key?) 'signerSignKey': base64Encode(key),
  };

  /// Reads one event.
  factory ChatChannelEvent.fromJson(Map<String, dynamic> json) {
    Uint8List? bytes(String key) {
      final value = json[key] as String?;
      return value == null ? null : base64Decode(value);
    }

    return ChatChannelEvent(
      id: (json['id'] as num).toInt(),
      channelId: (json['channelId'] as num).toInt(),
      kind: json['kind'] as String,
      actorId: (json['actorId'] as num?)?.toInt() ?? 0,
      payload: json['payload'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      signature: bytes('signature'),
      signerSignKey: bytes('signerSignKey'),
    );
  }
}
