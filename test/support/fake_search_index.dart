import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_search_index_controller.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/chat_search_storage.dart';

/// A [ChatSearchStorage] in memory, whose maps a test can read and break.
class MemoryChatSearchStorage implements ChatSearchStorage {
  /// Device keys by host.
  final Map<String, String> keys = {};

  /// Sealed files by host.
  final Map<String, Uint8List> files = {};

  /// When set, what reading a key throws, as a device without a keyring does.
  Object? keyFails;

  @override
  Future<String?> readKey(String host) async {
    if (keyFails case final e?) throw e;
    return keys[host];
  }

  @override
  Future<void> writeKey(String host, String value) async => keys[host] = value;

  @override
  Future<Uint8List?> read(String host) async => files[host];

  @override
  Future<void> write(String host, Uint8List sealed) async =>
      files[host] = sealed;

  @override
  Future<void> forget(String host) async {
    keys.remove(host);
    files.remove(host);
  }
}

/// A chat identity that a test unlocks and locks by setting [identity].
class FakeChatIdentity extends ChangeNotifier {
  /// Starts unlocked as [_identity], or locked with null.
  FakeChatIdentity(this._identity);

  ChatIdentity? _identity;

  /// The unlocked identity, or null while locked.
  ChatIdentity? get identity => _identity;

  set identity(ChatIdentity? next) {
    _identity = next;
    notifyListeners();
  }

  /// The active Quark.
  String host = 'https://quark.local';
}

/// An index over [storage] for [account], started, and open by the time the
/// returned future completes unless [account] is locked.
Future<ChatSearchIndexController> openSearchIndex(
  ChatCrypto crypto,
  FakeChatIdentity account,
  MemoryChatSearchStorage storage, {
  Stream<FileEvent> events = const Stream.empty(),
  DateTime Function()? now,
  int maxChars = 1 << 20,
}) async {
  final index = ChatSearchIndexController(
    storage: storage,
    identity: () => account.identity,
    host: () => account.host,
    crypto: () => crypto,
    keyChanges: account,
    events: events,
    now: now,
    maxChars: maxChars,
  )..start();
  await pumpEventQueue();
  return index;
}

/// Lets everything already queued run.
Future<void> pumpEventQueue() => Future<void>.delayed(Duration.zero);
