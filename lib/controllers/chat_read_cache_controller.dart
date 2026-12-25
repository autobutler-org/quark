import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/models/chat_cached_window.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_outbox_codec.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/chat_read_cache_storage.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:sodium/sodium_sumo.dart';

/// What this device keeps of the chat it has read, for the signed-in account
/// on the active Quark, so Chat opens with no connection (#5430).
///
/// On native it keeps the channel list, and for each channel opened its
/// members, this account's key grants and its newest
/// [ChatConfig.readCacheMessagesPerChannel] messages. Messages stay the
/// ciphertext the Quark served and grants stay sealed to the account, so a
/// file holds no message text and no channel key; channel names, member names
/// and who wrote when are inside the sealed file.
///
/// - [start] follows the chat identity: unlocking opens the cache, and
///   locking writes what is pending and forgets the key. Each file is sealed
///   under a key made from a random key in the platform keystore and the
///   identity together (`ChatOutboxCodec.deriveEnvelopeKey`), bound to the
///   Quark, the account, the file's kind and its channel, so neither half
///   opens one alone and a file moved or renamed doesn't open. One that
///   doesn't open is deleted.
/// - Signing out deletes the key, then the files. `AppSettings.removeHost`
///   does the same for every account of a Quark.
/// - [isOpen] is false on the web, while locked, and where the keystore can't
///   be used. Every save then does nothing and every read answers null.
/// - Saves wait [saveDelay], so a burst is one write; `immediate` skips the
///   wait, which is how a deletion leaves the disk at once.
/// - [saveChannels] drops the files of every channel the account no longer
///   lists. A channel's messages are dropped [maxAge] after they were last
///   written, and the ones written longest ago go first past [maxBytes].
/// - [readWindow] leaves out messages past the channel's auto-delete period.
///
/// Nothing here makes a request.
class ChatReadCacheController extends ChangeNotifier with SafeNotifier {
  /// Builds a cache. Every collaborator has a real default; tests pass fakes.
  ChatReadCacheController({
    ChatReadCacheStorage? storage,
    ChatIdentity? Function()? identity,
    String? Function()? host,
    int? Function()? userId,
    ChatCrypto? Function()? crypto,
    Listenable? keyChanges,
    Listenable? sessionChanges,
    String? Function()? sessionToken,
    DateTime Function()? now,
    this.saveDelay = ChatConfig.readCacheSaveDelay,
    this.maxAge = ChatConfig.readCacheMaxAge,
    this.maxBytes = ChatConfig.readCacheMaxBytes,
  }) : _storage = storage ?? chatReadCacheStorage,
       _identity = identity ?? (() => ChatKeysController.instance.identity),
       _host = host ?? (() => ChatKeysController.instance.identityHost),
       _userId = userId ?? (() => AppSettings.instance.userId.value),
       _crypto = crypto ?? (() => ChatKeysController.instance.crypto),
       _keyChanges = keyChanges ?? ChatKeysController.instance,
       _sessionChanges =
           sessionChanges ?? AppSettings.instance.sessionTokenNotifier,
       _sessionToken =
           sessionToken ?? (() => AppSettings.instance.sessionToken),
       _now = now ?? DateTime.now;

  /// The app's cache.
  static final ChatReadCacheController instance = ChatReadCacheController();

  static const _version = 1;
  static const _channelsKind = 'channels';
  static const _membersKind = 'members';
  static const _keysKind = 'keys';
  static const _windowKind = 'window';

  final ChatReadCacheStorage? _storage;
  final ChatIdentity? Function() _identity;
  final String? Function() _host;
  final int? Function() _userId;
  final ChatCrypto? Function() _crypto;
  final Listenable _keyChanges;
  final Listenable _sessionChanges;
  final String? Function() _sessionToken;
  final DateTime Function() _now;

  /// How long a save waits for more changes before it is written.
  final Duration saveDelay;

  /// How long a channel's messages are kept after they were last written.
  final Duration maxAge;

  /// The most bytes kept for the account.
  final int maxBytes;

  bool _started = false;
  ChatIdentity? _openedFor;
  String? _openHost;
  int? _openUserId;
  SecureKey? _fileKey;
  Future<void>? _opening;

  /// What each file waiting to be written will hold, by file name.
  final Map<
    String,
    ({String kind, int id, Map<String, dynamic> Function() body})
  >
  _pending = {};
  final Map<String, Timer> _timers = {};

  /// Each listed channel's auto-delete period in days, 0 for none.
  final Map<int, int> _retention = {};

  /// Whether chat read here is being kept and can be read back.
  bool get isOpen => _fileKey != null;

  /// Starts following the chat identity and sign-outs. Does nothing on the
  /// web. Call once at startup.
  void start() {
    if (_storage == null || _started) return;
    _started = true;
    _keyChanges.addListener(_onKeysChanged);
    _sessionChanges.addListener(_onSessionChanged);
    _onKeysChanged();
  }

  /// Keeps [channels] as the channel list, and drops what is kept of any
  /// channel not in it.
  void saveChannels(List<ChatChannel> channels) {
    if (!isOpen) return;
    _rememberRetention(channels);
    _save(
      _channelsKind,
      0,
      () => {
        'channels': [for (final c in channels) c.toJson()],
      },
    );
    unawaited(_keepChannels({for (final c in channels) c.id}));
  }

  /// The channel list last kept, or null with none.
  Future<List<ChatChannel>?> readChannels() async {
    final body = await _read(_channelsKind, 0);
    if (body == null) return null;
    final channels = [
      for (final c in body['channels'] as List? ?? const [])
        ChatChannel.fromJson(c as Map<String, dynamic>),
    ];
    _rememberRetention(channels);
    return channels;
  }

  /// Keeps [members] as channel [channelId]'s member list.
  void saveMembers(int channelId, List<ChatMember> members) => _save(
    _membersKind,
    channelId,
    () => {
      'members': [for (final m in members) m.toJson()],
    },
  );

  /// Channel [channelId]'s member list last kept, or null with none.
  Future<List<ChatMember>?> readMembers(int channelId) async {
    final body = await _read(_membersKind, channelId);
    if (body == null) return null;
    return [
      for (final m in body['members'] as List? ?? const [])
        ChatMember.fromJson(m as Map<String, dynamic>),
    ];
  }

  /// Keeps [keys], channel [channelId]'s key versions and this account's
  /// sealed grants of them. Written at once: a grant that only reached memory
  /// would leave the channel unreadable offline.
  void saveKeys(int channelId, ChatChannelKeys keys) =>
      _save(_keysKind, channelId, keys.toJson, immediate: true);

  /// Channel [channelId]'s keys last kept, or null with none.
  Future<ChatChannelKeys?> readKeys(int channelId) async {
    final body = await _read(_keysKind, channelId);
    return body == null ? null : ChatChannelKeys.fromJson(body);
  }

  /// Keeps [window] as channel [channelId]'s messages. With [immediate] it
  /// is written now rather than after [saveDelay], as a deletion is.
  void saveWindow(
    int channelId,
    ChatCachedWindow window, {
    bool immediate = false,
  }) => _save(_windowKind, channelId, window.toJson, immediate: immediate);

  /// Channel [channelId]'s messages last kept, without those past its
  /// auto-delete period, or null with none.
  Future<ChatCachedWindow?> readWindow(int channelId) async {
    final body = await _read(_windowKind, channelId);
    if (body == null) return null;
    final window = ChatCachedWindow.fromJson(body);
    final days = _retention[channelId] ?? 0;
    if (days <= 0) return window;
    final cutoff = _now().toUtc().subtract(Duration(days: days));
    return ChatCachedWindow(
      messages: [
        for (final m in window.messages)
          if (!m.createdAt.isBefore(cutoff)) m,
      ],
      events: window.events,
      hasOlder: window.hasOlder,
    );
  }

  /// Drops everything kept of channel [channelId], as when the account
  /// leaves it or it is deleted.
  Future<void> removeChannel(int channelId) async {
    final storage = _storage;
    final host = _openHost;
    final userId = _openUserId;
    for (final kind in const [_membersKind, _keysKind, _windowKind]) {
      final name = _name(kind, channelId);
      _timers.remove(name)?.cancel();
      _pending.remove(name);
      if (storage != null && host != null && userId != null) {
        await storage.delete(host, userId, name);
      }
    }
  }

  /// Writes every save still waiting.
  Future<void> flush() async {
    for (final name in _pending.keys.toList()) {
      await _write(name);
    }
  }

  @override
  void dispose() {
    if (_started) {
      _keyChanges.removeListener(_onKeysChanged);
      _sessionChanges.removeListener(_onSessionChanged);
    }
    _close(writePending: false);
    super.dispose();
  }

  static String _name(String kind, int id) => '${kind}_$id';

  void _rememberRetention(List<ChatChannel> channels) {
    _retention
      ..clear()
      ..addEntries(channels.map((c) => MapEntry(c.id, c.retentionDays)));
  }

  void _save(
    String kind,
    int id,
    Map<String, dynamic> Function() body, {
    bool immediate = false,
  }) {
    if (!isOpen) return;
    final name = _name(kind, id);
    _pending[name] = (kind: kind, id: id, body: body);
    _timers.remove(name)?.cancel();
    if (immediate || saveDelay == Duration.zero) {
      unawaited(_write(name));
    } else {
      _timers[name] = Timer(saveDelay, () => unawaited(_write(name)));
    }
  }

  Future<void> _write(String name) async {
    _timers.remove(name)?.cancel();
    final pending = _pending.remove(name);
    final storage = _storage;
    final crypto = _crypto();
    final key = _fileKey;
    final host = _openHost;
    final userId = _openUserId;
    if (pending == null ||
        storage == null ||
        crypto == null ||
        key == null ||
        host == null ||
        userId == null) {
      return;
    }
    final plain = utf8.encode(jsonEncode({'v': _version, ...pending.body()}));
    final Uint8List sealed;
    try {
      sealed = crypto.encrypt(
        plain,
        key,
        additionalData: ChatOutboxCodec.storeAad(
          host: host,
          userId: userId,
          kind: pending.kind,
          id: pending.id,
        ),
      );
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
    await storage.write(host, userId, name, sealed);
    if (pending.kind == _windowKind) await _evict(host, userId);
  }

  Future<Map<String, dynamic>?> _read(String kind, int id) async {
    await _opening;
    final storage = _storage;
    final crypto = _crypto();
    final key = _fileKey;
    final host = _openHost;
    final userId = _openUserId;
    if (storage == null ||
        crypto == null ||
        key == null ||
        host == null ||
        userId == null) {
      return null;
    }
    final name = _name(kind, id);
    // What is about to be written is newer than the file.
    final pending = _pending[name];
    if (pending != null) return pending.body();
    final sealed = await storage.read(host, userId, name);
    if (sealed == null || !identical(key, _fileKey)) return null;
    try {
      final plain = crypto.decrypt(
        sealed,
        key,
        additionalData: ChatOutboxCodec.storeAad(
          host: host,
          userId: userId,
          kind: kind,
          id: id,
        ),
      );
      try {
        final body = jsonDecode(utf8.decode(plain));
        if (body is! Map<String, dynamic> || body['v'] != _version) {
          throw const FormatException('not a read cache file');
        }
        return body;
      } finally {
        plain.fillRange(0, plain.length, 0);
      }
    } on Object catch (e) {
      // Moved from another account or channel, written under another
      // identity, or cut short: it is no use, so it goes.
      debugPrint('[chat_read_cache_controller.dart] $name dropped: $e');
      await storage.delete(host, userId, name);
      return null;
    }
  }

  /// Drops the files of every channel not in [ids].
  Future<void> _keepChannels(Set<int> ids) async {
    final storage = _storage;
    final host = _openHost;
    final userId = _openUserId;
    if (storage == null || host == null || userId == null) return;
    for (final file in await storage.list(host, userId)) {
      final id = int.tryParse(file.name.split('_').last);
      if (file.name == _name(_channelsKind, 0) || id == null) continue;
      if (!ids.contains(id)) await removeChannel(id);
    }
  }

  /// Drops channels' messages written more than [maxAge] ago, then the ones
  /// written longest ago while the account's files pass [maxBytes].
  Future<void> _evict(String host, int userId) async {
    final storage = _storage;
    if (storage == null) return;
    final files = await storage.list(host, userId);
    var total = files.fold<int>(0, (sum, f) => sum + f.bytes);
    final windows =
        files.where((f) => f.name.startsWith('${_windowKind}_')).toList()
          ..sort((a, b) => a.modified.compareTo(b.modified));
    final cutoff = _now().subtract(maxAge);
    for (final file in windows) {
      if (!file.modified.isBefore(cutoff) && total <= maxBytes) continue;
      await storage.delete(host, userId, file.name);
      total -= file.bytes;
    }
  }

  void _onKeysChanged() {
    final identity = _identity();
    final host = _host();
    final userId = _userId();
    if (identical(identity, _openedFor) &&
        host == _openHost &&
        userId == _openUserId) {
      return;
    }
    _close(writePending: true);
    if (identity == null || host == null || userId == null) return;
    _openedFor = identity;
    _openHost = host;
    _openUserId = userId;
    _opening = _open(identity, host, userId);
  }

  Future<void> _open(ChatIdentity identity, String host, int userId) async {
    final storage = _storage;
    final crypto = _crypto();
    if (storage == null || crypto == null) return;
    bool superseded() =>
        isDisposed ||
        !identical(_openedFor, identity) ||
        _openHost != host ||
        _openUserId != userId;
    try {
      var encoded = await storage.readKey(host, userId);
      if (superseded()) return;
      if (encoded == null) {
        encoded = base64Encode(
          crypto.sodium.randombytes.buf(ChatOutboxCodec.deviceKeyBytes),
        );
        await storage.writeKey(host, userId, encoded);
        if (superseded()) return;
      }
      _fileKey = ChatOutboxCodec.deriveEnvelopeKey(
        crypto,
        identity,
        base64Decode(encoded),
      );
      notifyListeners();
      unawaited(_evict(host, userId));
    } catch (e) {
      // No keystore, as on a Linux desktop without a keyring: nothing is
      // kept, and chat works as it does on the web.
      debugPrint('[chat_read_cache_controller.dart] cache unavailable: $e');
    }
  }

  /// Forgets the key. With [writePending] the saves still waiting are
  /// written first, sealed before the key goes.
  void _close({required bool writePending}) {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    final key = _fileKey;
    if (writePending && key != null) {
      // Each write seals before its first await, so the key can go after.
      for (final name in _pending.keys.toList()) {
        unawaited(_write(name));
      }
    }
    _pending.clear();
    _fileKey = null;
    key?.dispose();
    _openedFor = null;
    _openHost = null;
    _openUserId = null;
    _opening = null;
    _retention.clear();
    if (key != null && !isDisposed) notifyListeners();
  }

  void _onSessionChanged() {
    if (_sessionToken() != null) return;
    final host = _openHost ?? _host();
    final userId = _openUserId ?? _userId();
    _close(writePending: false);
    if (host != null && userId != null) {
      unawaited(_storage?.forget(host, userId));
    }
  }
}
