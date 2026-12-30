import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/models/chat_keys.dart';
import 'package:quark/models/chat_room.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_identity_trust_store.dart';
import 'package:quark/services/chat_room_media.dart';

/// Turns a channel's keys into the keys of its voice room (#5937, #5939), and
/// decides whose sound may be played.
class ChatRoomKeys {
  /// Reads channel keys from [channelKeys] and pins from [trustStore].
  /// [fetchPublicKeys] asks the Quark for an account's published keys.
  const ChatRoomKeys({
    required this.channelKeys,
    required this.trustStore,
    required this.fetchPublicKeys,
  });

  /// The app's opened channel keys.
  final ChatChannelKeysController channelKeys;

  /// This device's pinned identity keys.
  final ChatIdentityTrustStore trustStore;

  /// Fetches an account's published keys, null when it has none.
  final Future<ChatPublicKeys?> Function(int userId) fetchPublicKeys;

  /// How many versions of a channel's key fit in a key ring, whose index is
  /// `version % 16`.
  static const _ringSize = 16;

  /// The versions of [channelId]'s key this account holds, newest first.
  Iterable<int> _held(int channelId) sync* {
    for (var v = channelKeys.currentVersion(channelId); v > 0; v--) {
      if (channelKeys.keyFor(channelId, v) != null) yield v;
    }
  }

  /// The keys [userId]'s stay [joinId] in [channelId] sends under: one for
  /// each of the newest versions this account holds, so sound under the old
  /// key still plays while a new one goes around.
  ChatRoomKeyRing ringFor(
    ChatCrypto crypto, {
    required int channelId,
    required int userId,
    required Uint8List joinId,
  }) {
    final newest = channelKeys.currentVersion(channelId);
    final ring = <int, Uint8List>{};
    for (final version in _held(channelId)) {
      if (version <= newest - _ringSize) break;
      final key = crypto.roomFrameKey(
        channelKeys.keyFor(channelId, version)!,
        channelId: channelId,
        version: version,
        userId: userId,
        joinId: joinId,
      );
      ring[ChatCrypto.roomKeyIndex(version)] = key.extractBytes();
      key.dispose();
    }
    return ring;
  }

  /// Checks that [member]'s announcement opens under a key of [channelId], is
  /// signed by the identity key this device has pinned for them, and names the
  /// stay the Quark says they are in. Throws a [RoomJoinException] saying why
  /// not: their sound must not be played.
  Future<void> check(
    ChatCrypto crypto,
    ChatRoomMember member, {
    required int channelId,
    DateTime? now,
  }) async {
    final published = (await fetchPublicKeys(member.userId))?.signPublicKey;
    if (published == null) {
      throw const RoomJoinException(RoomJoinRefusal.badSignature);
    }
    final seen = await trustStore.observeSignKey(member.userId, published);
    final pinned = trustStore.pinFor(member.userId)?.signPublicKey;
    if (seen == ChatKeyObservation.changed || pinned == null) {
      throw const RoomJoinException(RoomJoinRefusal.notPinnedKey);
    }
    // The Quark passes on an announcement without the key version it is sealed
    // under, so try each. One sealed under another version doesn't decrypt.
    for (final version in _held(channelId).toList()) {
      // A new grant can arrive while the lines above wait.
      final key = channelKeys.keyFor(channelId, version);
      if (key == null) continue;
      final Uint8List joinId;
      try {
        joinId = crypto.openRoomJoin(
          member.announcement,
          key,
          channelId: channelId,
          keyVersion: version,
          userId: member.userId,
          signPublicKey: published,
          pinnedSignPublicKey: pinned,
          now: now,
        );
      } on RoomJoinException catch (e) {
        if (e.reason == RoomJoinRefusal.unreadable) continue;
        rethrow;
      }
      if (listEquals(joinId, member.joinId)) return;
      throw const RoomJoinException(RoomJoinRefusal.badSignature);
    }
    throw const RoomJoinException(RoomJoinRefusal.unreadable);
  }
}
