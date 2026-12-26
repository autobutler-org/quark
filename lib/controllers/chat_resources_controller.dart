import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/models/chat_channel_resource.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/router.dart';
import 'package:quark/services/album_service.dart';
import 'package:quark/services/chat_identity_trust_store.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/album_link.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Sealed bytes and optional Ed25519 signature ready to upload to
/// `POST /api/v1/chat/channels/{id}/resources` (#5538).
typedef SealedChannelResource = ({
  int keyVersion,
  Uint8List nonce,
  Uint8List ciphertext,
  Uint8List? signature,
  Uint8List? signingPubKey,
});

/// Result of opening and verifying one stored [ChatChannelResource] on the
/// device (#5538). [plain] is null when the required channel key version is
/// not yet held on this device.
typedef OpenedChannelResource = ({Uint8List? plain, bool verified});

/// One channel's standing links to household items (#5538) — docs, sheets,
/// folders, files, and photo albums — capped at [maxResources] (25 by default)
/// and sealed end-to-end under the channel's symmetric key.
///
/// - [setChannel] scopes the controller to the active channel and loads its
///   standing resources when [loadNow] is true.
/// - [attach] seals `{ "v": 1, "kind": ..., "path": ..., "albumId": ..., "label": ... }`
///   under the channel's active key version, signs with the account's (or
///   anonymous channel's) Ed25519 signing key, and uploads ciphertext only.
/// - [remove] removes the link row from the channel without touching any file
///   or album, rolling back if the Quark refuses.
/// - [resolveOpenRoute] performs a live open-time permission check against
///   Files (`statFile`) or Photos (`listAlbums`) before navigating, marking the
///   row unavailable (`isUnavailable: true`) on 403/404 without leaking paths
///   or file contents.
/// - Missing channel key versions show `isLocked: true` and decrypt in place as
///   soon as `keyChanges` fires; `chat_resources_changed` keeps open devices
///   in sync live.
class ChatResourcesController extends ChangeNotifier with SafeNotifier {
  /// Builds a controller. Every collaborator defaults lazily without touching
  /// platform channels so pure-Dart `test(...)` suites run without
  /// `WidgetsFlutterBinding`.
  ChatResourcesController({
    Future<({List<ChatChannelResource> resources, int maxResources})> Function(
      int channelId,
    )?
    listResources,
    Future<ChatChannelResource> Function(
      int channelId, {
      required int keyVersion,
      required Uint8List ciphertext,
      required Uint8List nonce,
      Uint8List? signature,
      Uint8List? signingPubKey,
    })?
    addResource,
    Future<void> Function(int channelId, int resourceId)? removeResource,
    Future<bool> Function(int channelId)? ensureKeys,
    Future<SealedChannelResource> Function(int channelId, Uint8List plaintext)?
    sealPayload,
    OpenedChannelResource Function(ChatChannelResource resource)? openPayload,
    Future<({bool isDir, String fileType, String name})> Function(
      String path, {
      String? serial,
    })?
    checkFileAccess,
    Future<List<PhotoAlbum>> Function({bool tree})? listAlbums,
    bool Function()? isUnlocked,
    Listenable? keyChanges,
    Stream<FileEvent>? events,
  }) : _listResources = listResources ?? ChatMessagesService.listResources,
       _addResource = addResource ?? ChatMessagesService.addResource,
       _removeResource = removeResource ?? ChatMessagesService.removeResource,
       _ensureKeys =
           ensureKeys ?? ChatChannelKeysController.instance.ensureKeys,
       _sealPayload = sealPayload ?? _defaultSealPayload,
       _openPayload = openPayload ?? _defaultOpenPayload,
       _checkFileAccess = checkFileAccess ?? FilesService.statFile,
       _listAlbums = listAlbums ?? AlbumService.listAlbums,
       _isUnlocked =
           isUnlocked ?? (() => ChatKeysController.instance.isUnlocked),
       _keyChanges =
           keyChanges ??
           Listenable.merge([
             ChatKeysController.instance,
             ChatChannelKeysController.instance,
             ChatIdentityTrustStore.instance,
           ]) {
    _keyChanges.addListener(_onKeysChanged);
    _events = (events ?? EventsService.instance.events).listen(_onEvent);
  }

  /// Default per-channel standing resource limit.
  static const int defaultMaxResources = 25;

  final Future<({List<ChatChannelResource> resources, int maxResources})>
  Function(int channelId)
  _listResources;
  final Future<ChatChannelResource> Function(
    int channelId, {
    required int keyVersion,
    required Uint8List ciphertext,
    required Uint8List nonce,
    Uint8List? signature,
    Uint8List? signingPubKey,
  })
  _addResource;
  final Future<void> Function(int channelId, int resourceId) _removeResource;
  final Future<bool> Function(int channelId) _ensureKeys;
  final Future<SealedChannelResource> Function(
    int channelId,
    Uint8List plaintext,
  )
  _sealPayload;
  final OpenedChannelResource Function(ChatChannelResource resource)
  _openPayload;
  final Future<({bool isDir, String fileType, String name})> Function(
    String path, {
    String? serial,
  })
  _checkFileAccess;
  final Future<List<PhotoAlbum>> Function({bool tree}) _listAlbums;
  final bool Function() _isUnlocked;
  final Listenable _keyChanges;
  late final StreamSubscription<FileEvent> _events;

  int? _channelId;
  int _generation = 0;
  List<ChatChannelResource> _resources = const [];
  int _maxResources = defaultMaxResources;
  bool _read = false;

  /// Decrypted payload by resource id for every resource whose key is held.
  final Map<int, ChatChannelResourcePayload> _payloads = {};

  /// Resource ids currently waiting on a channel key version.
  final Set<int> _waitingIds = {};

  /// Resource ids whose Ed25519 signature was missing or failed verification.
  final Set<int> _unverifiedIds = {};

  /// Resource ids whose open-time permission check reported 403/404.
  final Set<int> _unavailableIds = {};

  /// Channels whose keys were requested since chat last unlocked.
  final Set<int> _keysAsked = {};

  /// The active channel id, or null when no readable channel is open.
  int? get channelId => _channelId;

  /// The active channel's standing resources, most recently attached first.
  List<ChatChannelResource> get resources => _resources;

  /// Maximum standing resources allowed in the active channel.
  int get maxResources => _maxResources;

  /// How many standing resources the active channel currently holds.
  int get count => _resources.length;

  /// Whether the active channel has reached [maxResources].
  bool get isAtCapacity =>
      _resources.length >= _maxResources && _maxResources > 0;

  /// Whether the resource list is currently loading.
  bool isLoading = false;

  /// Why the last [load] failed, for `Errors.message`; null when it succeeded.
  Object? error;

  /// Decrypted payload for [resourceId], or null while waiting for its key.
  ChatChannelResourcePayload? payloadOf(int resourceId) =>
      _payloads[resourceId];

  /// Whether [resourceId] is waiting for a channel key grant.
  bool isWaitingForKey(int resourceId) => _waitingIds.contains(resourceId);

  /// Whether [resourceId] is unsigned or failed signature verification.
  bool isUnverified(int resourceId) => _unverifiedIds.contains(resourceId);

  /// Whether [resourceId] was marked unavailable on its last open check.
  bool isUnavailable(int resourceId) => _unavailableIds.contains(resourceId);

  /// Finds stored resource [resourceId], or null when not present.
  ChatChannelResource? find(int resourceId) =>
      _resources.where((r) => r.id == resourceId).firstOrNull;

  /// Switches the active channel to [channelId] and loads its resources when
  /// [loadNow] is true.
  void setChannel(int? channelId, {bool loadNow = true}) {
    if (_channelId == channelId) {
      if (channelId != null && loadNow && !_read && !isLoading) {
        unawaited(load());
      }
      return;
    }
    _generation++;
    _channelId = channelId;
    _resources = const [];
    _maxResources = defaultMaxResources;
    _payloads.clear();
    _waitingIds.clear();
    _unverifiedIds.clear();
    _unavailableIds.clear();
    _read = false;
    isLoading = false;
    error = null;
    notifyListeners();
    if (channelId != null && loadNow) {
      unawaited(load());
    }
  }

  /// Fetches the active channel's standing resources. Failures land in [error].
  Future<void> load() async {
    final target = _channelId;
    if (target == null) return;
    final gen = ++_generation;
    isLoading = true;
    notifyListeners();
    try {
      final result = await _listResources(target);
      if (isDisposed || gen != _generation || _channelId != target) return;
      _resources = List.unmodifiable(result.resources);
      _maxResources = result.maxResources;
      _read = true;
      error = null;
      _payloads.clear();
      _waitingIds.clear();
      _unverifiedIds.clear();
      final liveIds = {for (final r in _resources) r.id};
      _unavailableIds.removeWhere((id) => !liveIds.contains(id));
      for (final r in _resources) {
        _decryptOne(r);
      }
    } catch (e) {
      if (isDisposed || gen != _generation || _channelId != target) return;
      error = e;
    } finally {
      if (!isDisposed && gen == _generation && _channelId == target) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Seals [payload] under the active channel's current symmetric key, signs
  /// it, and attaches it to the channel. Rethrows refusals (such as 409 at 25
  /// resources) for `Errors.chatResource`.
  Future<ChatChannelResource> attach(ChatChannelResourcePayload payload) async {
    final target = _channelId;
    if (target == null) {
      throw StateError('no open channel to attach a resource to');
    }
    final sealed = await _sealPayload(target, payload.encode());
    final created = await _addResource(
      target,
      keyVersion: sealed.keyVersion,
      ciphertext: sealed.ciphertext,
      nonce: sealed.nonce,
      signature: sealed.signature,
      signingPubKey: sealed.signingPubKey,
    );
    if (!isDisposed && _channelId == target) {
      _resources = [
        created,
        for (final existing in _resources)
          if (existing.id != created.id) existing,
      ];
      _decryptOne(created);
      notifyListeners();
    }
    return created;
  }

  /// Removes standing resource [resourceId] from the active channel without
  /// modifying or deleting any underlying file or album. Optimistically drops
  /// the row immediately and restores it if the Quark refuses.
  Future<void> remove(int resourceId) async {
    final target = _channelId;
    if (target == null) return;
    final at = _resources.indexWhere((r) => r.id == resourceId);
    final removed = at >= 0 ? _resources[at] : null;
    final wasUnavailable = _unavailableIds.contains(resourceId);
    if (at >= 0) {
      _resources = [..._resources]..removeAt(at);
      notifyListeners();
    }
    try {
      await _removeResource(target, resourceId);
      if (!isDisposed && _channelId == target) {
        _payloads.remove(resourceId);
        _waitingIds.remove(resourceId);
        _unverifiedIds.remove(resourceId);
        _unavailableIds.remove(resourceId);
      }
    } catch (_) {
      if (!isDisposed &&
          _channelId == target &&
          removed != null &&
          find(resourceId) == null) {
        _resources = [..._resources]
          ..insert(at.clamp(0, _resources.length), removed);
        if (wasUnavailable) _unavailableIds.add(resourceId);
        _decryptOne(removed);
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Checks live open-time permissions against Files (`statFile`) or Photos
  /// (`listAlbums`) and returns the exact app route to navigate to.
  ///
  /// Throws [ChatResourceUnavailableException] and marks [resourceId]
  /// `isUnavailable: true` when the signed-in account lacks access (403) or
  /// the target was moved or deleted (404), without exposing any path or file
  /// contents.
  Future<String?> resolveOpenRoute(
    int resourceId, {
    String? from,
    Set<String>? grantedApps,
  }) async {
    final payload = _payloads[resourceId];
    if (payload == null || _waitingIds.contains(resourceId)) return null;

    if (payload.kind == ChatChannelResourceKind.album) {
      final albumId = payload.albumId;
      if (albumId == null) {
        _markUnavailable(resourceId);
        throw const ChatResourceUnavailableException();
      }
      try {
        final albums = await _listAlbums(tree: true);
        if (!_containsAlbum(albums, albumId)) {
          _markUnavailable(resourceId);
          throw const ChatResourceUnavailableException();
        }
        _clearUnavailable(resourceId);
        return AppRoutes.photosAlbum(albumLink(albums, albumId));
      } on ApiException catch (e) {
        if (e.statusCode == 403 || e.statusCode == 404) {
          _markUnavailable(resourceId);
          throw const ChatResourceUnavailableException();
        }
        rethrow;
      }
    }

    final targetPath = payload.path ?? '';
    final serialOrNull = payload.serial.isEmpty ? null : payload.serial;
    try {
      final stat = await _checkFileAccess(targetPath, serial: serialOrNull);
      _clearUnavailable(resourceId);
      if (stat.isDir || payload.kind == ChatChannelResourceKind.folder) {
        return AppRoutes.filesPath(targetPath, serial: payload.serial);
      }
      return viewerRouteFor(
            targetPath,
            serial: serialOrNull,
            from: from,
            grantedApps: grantedApps,
          ) ??
          AppRoutes.viewFilePath(targetPath, serial: serialOrNull, from: from);
    } on FilesRequestException catch (e) {
      if (e.statusCode == 403 || e.statusCode == 404) {
        _markUnavailable(resourceId);
        throw const ChatResourceUnavailableException();
      }
      rethrow;
    } on DriveNotConnected {
      _markUnavailable(resourceId);
      throw const ChatResourceUnavailableException();
    } on ApiException catch (e) {
      if (e.statusCode == 403 || e.statusCode == 404) {
        _markUnavailable(resourceId);
        throw const ChatResourceUnavailableException();
      }
      rethrow;
    }
  }

  /// Builds decoupled view items for `QuarkChannelResourceList`.
  List<ChatChannelResourceItem> items({
    required String Function(int userId, String fallbackName) addedByName,
  }) => [for (final r in _resources) _buildItem(r, addedByName)];

  ChatChannelResourceItem _buildItem(
    ChatChannelResource r,
    String Function(int userId, String fallbackName) addedByName,
  ) {
    final attacher = r.addedBy == 0
        ? r.addedByName
        : addedByName(r.addedBy, r.addedByName);
    final addedLine = attacher.isEmpty ? '' : 'Added by $attacher';
    final locked = _waitingIds.contains(r.id);
    final payload = _payloads[r.id];
    if (locked || payload == null) {
      return ChatChannelResourceItem(
        id: '${r.id}',
        kind: ChatChannelResourceKind.locked,
        label: '',
        subtitle: addedLine,
        isLocked: true,
        isUnavailable: _unavailableIds.contains(r.id),
      );
    }
    final kindLabel = payload.kind.displayName;
    final subtitle = addedLine.isEmpty ? kindLabel : '$kindLabel · $addedLine';
    return ChatChannelResourceItem(
      id: '${r.id}',
      kind: payload.kind,
      label: payload.label,
      subtitle: subtitle,
      isUnavailable: _unavailableIds.contains(r.id),
      isUnverified: _unverifiedIds.contains(r.id),
    );
  }

  @override
  void dispose() {
    _events.cancel();
    _keyChanges.removeListener(_onKeysChanged);
    _payloads.clear();
    _waitingIds.clear();
    _unverifiedIds.clear();
    _unavailableIds.clear();
    super.dispose();
  }

  void _decryptOne(ChatChannelResource resource) {
    final unlocked = _isUnlocked();
    final opened = unlocked
        ? _openPayload(resource)
        : (plain: null, verified: false);
    final plain = opened.plain;
    if (plain == null) {
      _payloads.remove(resource.id);
      _unverifiedIds.remove(resource.id);
      _waitingIds.add(resource.id);
      if (!unlocked || !_keysAsked.add(resource.channelId)) return;
      _ensureKeys(resource.channelId).catchError((Object e) {
        debugPrint(
          '[chat_resources_controller.dart] keys for ${resource.channelId}: $e',
        );
        return false;
      });
      return;
    }
    final payload = ChatChannelResourcePayload.tryDecode(plain);
    if (payload == null) {
      _payloads.remove(resource.id);
      _unverifiedIds.remove(resource.id);
      _waitingIds.add(resource.id);
      return;
    }
    _waitingIds.remove(resource.id);
    _payloads[resource.id] = payload;
    if (opened.verified) {
      _unverifiedIds.remove(resource.id);
    } else {
      _unverifiedIds.add(resource.id);
    }
  }

  void _onKeysChanged() {
    if (!_isUnlocked()) _keysAsked.clear();
    final beforeLabels = {
      for (final e in _payloads.entries) e.key: e.value.label,
    };
    final beforeWaiting = Set.of(_waitingIds);
    final beforeUnverified = Set.of(_unverifiedIds);
    for (final r in _resources) {
      _decryptOne(r);
    }
    final afterLabels = {
      for (final e in _payloads.entries) e.key: e.value.label,
    };
    if (!mapEquals(beforeLabels, afterLabels) ||
        !setEquals(beforeWaiting, _waitingIds) ||
        !setEquals(beforeUnverified, _unverifiedIds)) {
      notifyListeners();
    }
  }

  void _onEvent(FileEvent event) {
    final data = event.data;
    if (data is! Map || _channelId == null) return;
    if (event.kind != 'chat_resources_changed') return;
    final eventChannel = (data['channelId'] as num?)?.toInt();
    if (eventChannel != _channelId) return;
    final id = (data['resourceId'] as num?)?.toInt();
    if (data['added'] == false && id != null) {
      _drop(id);
    } else if (_read || !isLoading) {
      if (id == null || find(id) == null) unawaited(load());
    }
  }

  void _drop(int resourceId) {
    if (find(resourceId) == null) return;
    _resources = [
      for (final r in _resources)
        if (r.id != resourceId) r,
    ];
    _payloads.remove(resourceId);
    _waitingIds.remove(resourceId);
    _unverifiedIds.remove(resourceId);
    _unavailableIds.remove(resourceId);
    notifyListeners();
  }

  void _markUnavailable(int resourceId) {
    if (_unavailableIds.add(resourceId)) notifyListeners();
  }

  void _clearUnavailable(int resourceId) {
    if (_unavailableIds.remove(resourceId)) notifyListeners();
  }

  static bool _containsAlbum(List<PhotoAlbum> albums, int targetId) {
    for (final album in albums) {
      if (album.id == targetId || _containsAlbum(album.children, targetId)) {
        return true;
      }
    }
    return false;
  }

  static Future<SealedChannelResource> _defaultSealPayload(
    int channelId,
    Uint8List plaintext,
  ) async {
    final channelKeys = ChatChannelKeysController.instance;
    final keys = ChatKeysController.instance;
    final crypto = keys.crypto;
    if (!keys.isUnlocked || crypto == null) {
      throw const MessageException('Unlock chat first.');
    }
    await channelKeys.ensureKeys(channelId);
    final version = channelKeys.currentVersion(channelId);
    final key = version > 0 ? channelKeys.keyFor(channelId, version) : null;
    if (version <= 0 || key == null) {
      throw const MessageException(
        'Waiting for a member to share the channel key.',
      );
    }
    final sealed = crypto.encryptResource(
      plaintext,
      key,
      channelId: channelId,
      keyVersion: version,
    );
    final signed = await channelKeys.signResource(
      channelId: channelId,
      keyVersion: version,
      nonce: sealed.nonce,
      ciphertext: sealed.ciphertext,
    );
    return (
      keyVersion: version,
      nonce: sealed.nonce,
      ciphertext: sealed.ciphertext,
      signature: signed.signature,
      signingPubKey: signed.signingPubKey,
    );
  }

  static OpenedChannelResource _defaultOpenPayload(
    ChatChannelResource resource,
  ) {
    final channelKeys = ChatChannelKeysController.instance;
    final crypto = ChatKeysController.instance.crypto;
    if (crypto == null) return (plain: null, verified: false);
    final key = channelKeys.keyFor(resource.channelId, resource.keyVersion);
    if (key == null) return (plain: null, verified: false);
    try {
      final plain = crypto.decryptResource(
        ciphertext: resource.ciphertext,
        nonce: resource.nonce,
        key: key,
        channelId: resource.channelId,
        keyVersion: resource.keyVersion,
      );
      final verified = channelKeys.verifyResource(
        channelId: resource.channelId,
        keyVersion: resource.keyVersion,
        addedBy: resource.addedBy,
        nonce: resource.nonce,
        ciphertext: resource.ciphertext,
        signature: resource.signature,
        signingPubKey: resource.signingPubKey,
      );
      return (plain: plain, verified: verified);
    } on Object {
      return (plain: null, verified: false);
    }
  }
}
