import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_search_entry.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/chat_search_storage.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/search_fold.dart';
import 'package:sodium/sodium_sumo.dart';

/// The chat messages this device has saved for search (#2429), for the
/// signed-in account on the active Quark.
///
/// Chat is end-to-end encrypted, so the Quark can't search it. On native this
/// keeps the text of the messages the app has opened, in memory while chat is
/// unlocked and in one sealed file between starts.
///
/// - [start] follows the chat identity: unlocking opens the file, and locking
///   writes what is pending and forgets everything in memory. The file's key
///   comes from a random key in the platform keystore and the identity
///   together ([ChatCrypto.searchIndexKey]), so neither opens it alone.
///   Signing out deletes the key and the file (`ChatKeysController.lock`).
/// - [isOpen] is false on the web, while locked, and where the keystore can't
///   be used. The chat page then searches the messages it has loaded.
/// - [putAll], [remove] and [replaceRange] keep it in step with what was
///   read. A deleted or edited message is dropped as its event arrives,
///   whichever page is open; the edited text comes back when it is next read.
/// - [keepChannels] drops every channel the account can no longer read, and
///   the messages past a channel's auto-delete period.
/// - The events socket has no replay, so a deletion made while this device
///   was away is found by reading the history again. [isChecked] says whether
///   that happened since the app started or last reconnected.
/// - Past [maxChars] the oldest messages go first, and [isFull] is true.
///
/// Nothing here makes a request, and no query or match leaves the device.
class ChatSearchIndexController extends ChangeNotifier with SafeNotifier {
  /// Builds an index. Every collaborator has a real default; tests pass
  /// fakes.
  ChatSearchIndexController({
    ChatSearchStorage? storage,
    ChatIdentity? Function()? identity,
    String? Function()? host,
    ChatCrypto? Function()? crypto,
    Listenable? keyChanges,
    Stream<FileEvent>? events,
    DateTime Function()? now,
    this.maxChars = ChatConfig.searchIndexMaxChars,
  }) : _storage = storage ?? chatSearchStorage,
       _identity = identity ?? (() => ChatKeysController.instance.identity),
       _host = host ?? (() => ChatKeysController.instance.identityHost),
       _crypto = crypto ?? (() => ChatKeysController.instance.crypto),
       _keyChanges = keyChanges ?? ChatKeysController.instance,
       _eventStream = events,
       _now = now ?? DateTime.now;

  /// The app's index.
  static final ChatSearchIndexController instance = ChatSearchIndexController();

  final ChatSearchStorage? _storage;
  final ChatIdentity? Function() _identity;
  final String? Function() _host;
  final ChatCrypto? Function() _crypto;
  final Listenable _keyChanges;
  final Stream<FileEvent>? _eventStream;
  final DateTime Function() _now;

  /// The most characters kept, counting [_entryOverhead] for each message.
  final int maxChars;

  static const _entryOverhead = 64;
  static const _version = 1;

  StreamSubscription<FileEvent>? _events;
  final Map<int, SplayTreeMap<int, ChatSearchEntry>> _channels = {};
  final Set<int> _complete = {};
  final Set<int> _checked = {};

  /// Each readable channel's auto-delete period in days, 0 for none; null
  /// until the channel list has loaded.
  Map<int, int>? _kept;

  /// The Quark [_kept] is from: another one's channels have other ids.
  String? _keptHost;

  ChatIdentity? _openedFor;
  String? _openHost;
  SecureKey? _fileKey;
  Timer? _saveSoon;
  int _chars = 0;
  bool _isFull = false;

  /// Whether messages are being saved and can be searched.
  bool get isOpen => _fileKey != null;

  /// Whether older messages were dropped to stay under [maxChars].
  bool get isFull => _isFull;

  /// Whether channel [channelId] has been read back to its first message.
  bool isComplete(int channelId) => _complete.contains(channelId);

  /// Whether channel [channelId]'s saved messages were compared with the
  /// Quark's since the app started or last reconnected.
  bool isChecked(int channelId) => _checked.contains(channelId);

  /// Records that channel [channelId]'s saved messages are current.
  void markChecked(int channelId) => _checked.add(channelId);

  /// The oldest message saved in channel [channelId], or null with none.
  int? oldestIn(int channelId) => _channels[channelId]?.firstKey();

  /// The newest message saved in channel [channelId], or null with none.
  int? newestIn(int channelId) => _channels[channelId]?.lastKey();

  /// Starts following the chat identity and the events socket. Does nothing
  /// on the web. Call once at startup.
  void start() {
    if (_storage == null) return;
    _keyChanges.addListener(_onKeysChanged);
    _events = (_eventStream ?? EventsService.instance.events).listen(_onEvent);
    _onKeysChanged();
  }

  /// Channel [channelId]'s saved messages containing [query], whatever the
  /// case or accent, newest first. A blank query matches nothing.
  // ponytail: scans the whole channel per read; index by word if a channel
  // of tens of thousands of messages stutters.
  List<ChatSearchEntry> search(int channelId, String query) {
    final needle = foldForSearch(query.trim());
    final channel = _channels[channelId];
    if (needle.isEmpty || channel == null) return const [];
    final cutoff = _cutoff(channelId);
    return [
      for (final entry in channel.values)
        if (entry.folded.contains(needle) &&
            (cutoff == null || entry.sentAt.isAfter(cutoff)))
          entry,
    ].reversed.toList();
  }

  /// Saves [entries] of channel [channelId] over any held under the same
  /// ids, and drops the messages in [removed].
  void putAll(
    int channelId,
    Iterable<ChatSearchEntry> entries, {
    Iterable<int> removed = const [],
  }) {
    if (!_accepts(channelId)) return;
    final dropped = removed.where((id) => _drop(channelId, id)).length;
    for (final entry in entries) {
      _put(channelId, entry);
    }
    _evict();
    _changed(saveNow: dropped > 0);
  }

  /// Drops message [messageId] of channel [channelId], if held.
  void remove(int channelId, int messageId) {
    if (_drop(channelId, messageId)) _changed(saveNow: true);
  }

  /// Makes [entries] everything saved in channel [channelId] from id [from]
  /// up to, but not including, [before]: what a page of history said. A
  /// [from] of 0 is the channel's beginning.
  void replaceRange(
    int channelId,
    Iterable<ChatSearchEntry> entries, {
    required int from,
    required int before,
  }) {
    if (!_accepts(channelId)) return;
    final current = {for (final e in entries) e.id};
    final gone = [
      for (final id in _channels[channelId]?.keys ?? const <int>[])
        if (id >= from && id < before && !current.contains(id)) id,
    ];
    if (from == 0) _complete.add(channelId);
    putAll(channelId, entries, removed: gone);
  }

  /// Drops every channel not readable in [channels], the account's list just
  /// loaded, and the messages past their channel's auto-delete period.
  void keepChannels(List<ChatChannel> channels) {
    _keptHost = _host();
    _kept = {
      for (final c in channels)
        if (c.canRead) c.id: c.retentionDays,
    };
    if (isOpen && _prune()) _changed(saveNow: true);
  }

  @override
  void dispose() {
    _events?.cancel();
    _keyChanges.removeListener(_onKeysChanged);
    _close();
    super.dispose();
  }

  bool _accepts(int channelId) =>
      isOpen && (_kept?.containsKey(channelId) ?? true);

  DateTime? _cutoff(int channelId) => switch (_kept?[channelId] ?? 0) {
    0 => null,
    final days => _now().subtract(Duration(days: days)),
  };

  /// Drops what [_kept] no longer allows. Whether anything went.
  bool _prune() {
    final kept = _kept;
    if (kept == null) return false;
    var pruned = false;
    for (final channelId in _channels.keys.toList()) {
      final cutoff = _cutoff(channelId);
      for (final entry in _channels[channelId]!.values.toList()) {
        if (kept.containsKey(channelId) &&
            (cutoff == null || entry.sentAt.isAfter(cutoff))) {
          continue;
        }
        _drop(channelId, entry.id);
        pruned = true;
      }
    }
    _complete.removeWhere((id) => !kept.containsKey(id));
    _checked.removeWhere((id) => !kept.containsKey(id));
    return pruned;
  }

  void _put(int channelId, ChatSearchEntry entry) {
    _drop(channelId, entry.id);
    (_channels[channelId] ??= SplayTreeMap())[entry.id] = entry;
    _chars += entry.text.length + _entryOverhead;
  }

  bool _drop(int channelId, int messageId) {
    final channel = _channels[channelId];
    final entry = channel?.remove(messageId);
    if (channel == null || entry == null) return false;
    if (channel.isEmpty) _channels.remove(channelId);
    _chars -= entry.text.length + _entryOverhead;
    return true;
  }

  /// Drops the oldest messages of any channel until the rest fit. Ids rise
  /// across the whole Quark, so the lowest is the oldest.
  void _evict() {
    while (_chars > maxChars) {
      final oldest = _channels.entries.reduce(
        (a, b) => a.value.firstKey()! < b.value.firstKey()! ? a : b,
      );
      _complete.remove(oldest.key);
      _drop(oldest.key, oldest.value.firstKey()!);
      _isFull = true;
    }
  }

  void _changed({required bool saveNow}) {
    _saveSoon?.cancel();
    if (saveNow) {
      _save();
    } else {
      _saveSoon = Timer(ChatConfig.searchIndexSaveDelay, _save);
    }
    notifyListeners();
  }

  // ponytail: seals and writes the whole index each time; split it by channel
  // if saving a full one drops frames.
  void _save() {
    _saveSoon?.cancel();
    _saveSoon = null;
    final key = _fileKey;
    final host = _openHost;
    final crypto = _crypto();
    if (key == null || host == null || crypto == null) return;
    final plain = utf8.encode(
      jsonEncode({
        'version': _version,
        'complete': _complete.toList(),
        'channels': {
          for (final MapEntry(key: id, value: messages) in _channels.entries)
            '$id': [for (final entry in messages.values) entry.toJson()],
        },
      }),
    );
    final sealed = crypto.encrypt(plain, key, additionalData: _aad(host));
    plain.fillRange(0, plain.length, 0);
    unawaited(_storage?.write(host, sealed));
  }

  static Uint8List _aad(String host) =>
      utf8.encode('quark-chat-search-v$_version\u0000$host');

  void _onKeysChanged() {
    final identity = _identity();
    if (identical(identity, _openedFor)) return;
    final wasOpen = isOpen;
    _close();
    _openedFor = identity;
    if (wasOpen) notifyListeners();
    if (identity != null) unawaited(_open(identity));
  }

  /// Opens [identity]'s index, or an empty one when there is no file or it
  /// won't open. Without a working keystore nothing is kept.
  Future<void> _open(ChatIdentity identity) async {
    final storage = _storage;
    final host = _host();
    final crypto = _crypto();
    if (storage == null || host == null || crypto == null) return;
    // A lock or another identity during any await wins. It also frees
    // [identity], which is why its key is derived only after this check.
    bool superseded() => isDisposed || !identical(_openedFor, identity);
    try {
      var encoded = await storage.readKey(host);
      if (superseded()) return;
      if (encoded == null) {
        encoded = base64Encode(
          crypto.sodium.randombytes.buf(ChatCrypto.searchDeviceKeyBytes),
        );
        await storage.writeKey(host, encoded);
        if (superseded()) return;
      }
      final sealed = await storage.read(host);
      if (superseded()) return;
      final key = crypto.searchIndexKey(identity, base64Decode(encoded));
      if (sealed != null) _load(crypto, sealed, key, host);
      _fileKey = key;
      _openHost = host;
      if (_keptHost != host) _kept = null;
      _prune();
      notifyListeners();
    } catch (e) {
      debugPrint('[chat_search_index_controller.dart] not kept: $e');
    }
  }

  void _load(ChatCrypto crypto, Uint8List sealed, SecureKey key, String host) {
    try {
      final plain = crypto.decrypt(sealed, key, additionalData: _aad(host));
      final json = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
      plain.fillRange(0, plain.length, 0);
      if (json['version'] != _version) return;
      final channels = json['channels'] as Map<String, dynamic>;
      for (final MapEntry(key: id, value: rows) in channels.entries) {
        for (final row in rows as List) {
          _put(int.parse(id), ChatSearchEntry.fromJson(row as List));
        }
      }
      _complete.addAll((json['complete'] as List).cast<int>());
    } catch (e) {
      debugPrint('[chat_search_index_controller.dart] starting empty: $e');
      _clear();
    }
  }

  /// Writes what is pending and forgets everything held.
  void _close() {
    if (_saveSoon != null) _save();
    _fileKey?.dispose();
    _fileKey = null;
    _openHost = null;
    _openedFor = null;
    _clear();
  }

  void _clear() {
    _channels.clear();
    _complete.clear();
    _checked.clear();
    _chars = 0;
    _isFull = false;
  }

  void _onEvent(FileEvent event) {
    switch (event.kind) {
      case 'resync':
        _checked.clear();
      case 'chat_message_deleted' || 'chat_message_edited':
        final data = event.data;
        if (data is! Map) return;
        final message = data['message'];
        final id = data['messageId'] ?? (message is Map ? message['id'] : null);
        if ((data['channelId'], id) case (
          final num channelId,
          final num messageId,
        )) {
          remove(channelId.toInt(), messageId.toInt());
        }
    }
  }
}
