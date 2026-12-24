import 'dart:convert';
import 'dart:typed_data';

/// Lifecycle state of one message in the durable on-device chat outbox (#3702).
enum ChatOutboxState {
  /// Sealed and persisted on disk, waiting to be posted to the Quark.
  queued,

  /// Currently being posted over HTTP; reset to [queued] on startup after a
  /// crash or app kill.
  sending,

  /// Stopped by a permanent refusal or 7-day expiry; waits for the user to
  /// retry, copy to draft, or discard.
  failed;

  /// Parses a serialized state name, defaulting unknown values to [queued].
  static ChatOutboxState parse(Object? raw) => switch (raw) {
    'sending' => ChatOutboxState.sending,
    'failed' => ChatOutboxState.failed,
    _ => ChatOutboxState.queued,
  };
}

/// Plain-language failure category persisted on a [ChatOutboxState.failed]
/// outbox entry (#3702). Raw exception text is never stored or displayed.
enum ChatOutboxFailureKind {
  /// Ciphertext exceeded the Quark's 16 KiB limit (HTTP 413).
  tooLong,

  /// Account no longer holds `send_messages` in the channel (HTTP 403).
  noPermission,

  /// Channel was deleted or the account was removed from it (HTTP 404).
  channelGone,

  /// Entry waited longer than `ChatConfig.outboxExpiry` (7 days) unconfirmed.
  expired,

  /// Nonce conflict on a distinct client message id (HTTP 409).
  conflict,

  /// Any other permanent refusal (HTTP 400, missing branch root, etc.).
  permanent;

  /// Parses a serialized failure kind, or null when absent or unknown.
  static ChatOutboxFailureKind? parse(Object? raw) => switch (raw) {
    'tooLong' => ChatOutboxFailureKind.tooLong,
    'noPermission' => ChatOutboxFailureKind.noPermission,
    'channelGone' => ChatOutboxFailureKind.channelGone,
    'expired' => ChatOutboxFailureKind.expired,
    'conflict' => ChatOutboxFailureKind.conflict,
    'permanent' => ChatOutboxFailureKind.permanent,
    _ => null,
  };
}

/// One queued, sending, or failed outbound chat message persisted in the
/// durable on-device outbox (#3702).
///
/// Only channel-key [ciphertext] and routing metadata are serialized to disk
/// inside the store's authenticated envelope; message plaintext never sits on
/// disk.
class ChatOutboxEntry {
  /// Creates an outbox entry.
  const ChatOutboxEntry({
    required this.clientMessageId,
    required this.channelId,
    required this.keyVersion,
    required this.ciphertext,
    required this.writtenAt,
    this.rootId,
    this.alsoToChannel = false,
    this.followUpClientMessageId,
    this.state = ChatOutboxState.queued,
    this.failureKind,
    this.attempts = 0,
    this.nextAttemptAt,
  });

  /// 128-bit random hex id, unique per send and preserved across restarts,
  /// retries, and key-rotation re-encryptions (#3531).
  final String clientMessageId;

  /// Target channel id.
  final int channelId;

  /// Parent channel message id when this is a side-conversation reply (#4345),
  /// or null for a channel message.
  final int? rootId;

  /// Whether storing this branch reply also enqueues a channel quote-reply
  /// (#4350) under [followUpClientMessageId].
  final bool alsoToChannel;

  /// Pre-assigned 128-bit client message id for the channel quote-reply when
  /// [alsoToChannel] is true.
  final String? followUpClientMessageId;

  /// Channel key version [ciphertext] was sealed under.
  final int keyVersion;

  /// `nonce(24) || XChaCha20-Poly1305` ciphertext under the channel key — the
  /// exact bytes posted to `POST /api/v0/chat/channels/{id}/messages`.
  final Uint8List ciphertext;

  /// Device UTC timestamp when the user tapped Send, used for display and
  /// 7-day expiry only.
  final DateTime writtenAt;

  /// Current lifecycle state of this entry.
  final ChatOutboxState state;

  /// Reason this entry stopped when [state] is [ChatOutboxState.failed].
  final ChatOutboxFailureKind? failureKind;

  /// Consecutive transient failure count, used for exponential backoff.
  final int attempts;

  /// Earliest UTC time the flusher may try this entry again (backoff or
  /// slow-mode `Retry-After` deadline).
  final DateTime? nextAttemptAt;

  /// Format version of the JSON payload stored inside `outbox.bin`.
  static const int formatVersion = 1;

  /// Returns a copy with selected fields replaced.
  ChatOutboxEntry copyWith({
    int? keyVersion,
    Uint8List? ciphertext,
    DateTime? writtenAt,
    ChatOutboxState? state,
    ChatOutboxFailureKind? failureKind,
    bool clearFailureKind = false,
    int? attempts,
    DateTime? nextAttemptAt,
    bool clearNextAttemptAt = false,
  }) => ChatOutboxEntry(
    clientMessageId: clientMessageId,
    channelId: channelId,
    rootId: rootId,
    alsoToChannel: alsoToChannel,
    followUpClientMessageId: followUpClientMessageId,
    keyVersion: keyVersion ?? this.keyVersion,
    ciphertext: ciphertext ?? this.ciphertext,
    writtenAt: writtenAt ?? this.writtenAt,
    state: state ?? this.state,
    failureKind: clearFailureKind ? null : (failureKind ?? this.failureKind),
    attempts: attempts ?? this.attempts,
    nextAttemptAt: clearNextAttemptAt
        ? null
        : (nextAttemptAt ?? this.nextAttemptAt),
  );

  /// Serializes this entry for the encrypted outbox envelope.
  Map<String, Object?> toJson() => {
    'clientMessageId': clientMessageId,
    'channelId': channelId,
    if (rootId != null) 'rootId': rootId,
    if (alsoToChannel) 'alsoToChannel': true,
    if (followUpClientMessageId != null)
      'followUpClientMessageId': followUpClientMessageId,
    'keyVersion': keyVersion,
    'ciphertext': base64Encode(ciphertext),
    'writtenAt': writtenAt.toUtc().toIso8601String(),
    'state': state.name,
    if (failureKind != null) 'failureKind': failureKind!.name,
    if (attempts > 0) 'attempts': attempts,
    if (nextAttemptAt != null)
      'nextAttemptAt': nextAttemptAt!.toUtc().toIso8601String(),
  };

  /// Parses one serialized outbox entry, or throws [FormatException] if invalid.
  static ChatOutboxEntry fromJson(Map<String, dynamic> json) {
    final clientMessageId = json['clientMessageId'];
    final channelId = json['channelId'];
    final keyVersion = json['keyVersion'];
    final ciphertext = json['ciphertext'];
    final writtenAt = json['writtenAt'];
    if (clientMessageId is! String ||
        clientMessageId.isEmpty ||
        channelId is! num ||
        keyVersion is! num ||
        ciphertext is! String ||
        writtenAt is! String) {
      throw const FormatException('invalid chat outbox entry');
    }
    final nextAttemptRaw = json['nextAttemptAt'];
    return ChatOutboxEntry(
      clientMessageId: clientMessageId,
      channelId: channelId.toInt(),
      rootId: (json['rootId'] as num?)?.toInt(),
      alsoToChannel: json['alsoToChannel'] == true,
      followUpClientMessageId: json['followUpClientMessageId'] is String
          ? json['followUpClientMessageId'] as String
          : null,
      keyVersion: keyVersion.toInt(),
      ciphertext: base64Decode(ciphertext),
      writtenAt: DateTime.parse(writtenAt).toUtc(),
      state: ChatOutboxState.parse(json['state']),
      failureKind: ChatOutboxFailureKind.parse(json['failureKind']),
      attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      nextAttemptAt: nextAttemptRaw is String
          ? DateTime.parse(nextAttemptRaw).toUtc()
          : null,
    );
  }

  /// Encodes [entries] as UTF-8 JSON bytes ready for the store AEAD envelope.
  static Uint8List encodeList(List<ChatOutboxEntry> entries) =>
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'version': formatVersion,
            'entries': [for (final entry in entries) entry.toJson()],
          }),
        ),
      );

  /// Decodes UTF-8 JSON bytes produced by [encodeList]. Throws
  /// [FormatException] when the payload is malformed or has an unknown version.
  static List<ChatOutboxEntry> decodeList(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic> ||
        decoded['version'] != formatVersion ||
        decoded['entries'] is! List) {
      throw const FormatException('invalid chat outbox payload');
    }
    return [
      for (final raw in decoded['entries'] as List)
        if (raw is Map<String, dynamic>)
          ChatOutboxEntry.fromJson(raw)
        else
          throw const FormatException('invalid chat outbox row'),
    ];
  }
}

/// Thrown when enqueuing another message would exceed the platform outbox
/// entry or byte ceiling.
class ChatOutboxFullException implements Exception {
  /// Creates the capacity exception.
  const ChatOutboxFullException();

  @override
  String toString() => 'ChatOutboxFullException';
}
