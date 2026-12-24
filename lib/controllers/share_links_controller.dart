import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/share_link.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/share_links_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef ListShareLinksFn =
    Future<List<ShareLink>> Function({String? deviceSerial, String? relPath});
typedef CreateShareLinkFn =
    Future<ShareLink> Function({
      required String deviceSerial,
      required String relPath,
      required int expiresInSeconds,
      String? password,
    });
typedef UpdateShareLinkExpiryFn =
    Future<ShareLink> Function({
      required int id,
      required int expiresInSeconds,
    });
typedef RevokeShareLinkFn = Future<void> Function(int id);
typedef ResolveShareUrlFn = Uri Function(String path);

/// Coordinates listing, creating, extending, and revoking expiring public share
/// links, either scoped to one file/folder or across the account (#1338).
///
/// Subscribes to `share_links_changed` and `resync` events so changes made on
/// another device appear without a manual refresh. Service calls default to
/// [ShareLinksService]; tests pass fakes without mocking.
class ShareLinksController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller. Pass [deviceSerial] and [relPath] to scope to one
  /// item (as in `ShareSheet`), or omit them to list every link the signed-in
  /// account manages (as in Settings › Account).
  ShareLinksController({
    this.deviceSerial,
    this.relPath,
    this.selfUsername,
    ListShareLinksFn listLinks = ShareLinksService.list,
    CreateShareLinkFn createLink = ShareLinksService.create,
    UpdateShareLinkExpiryFn updateExpiry = ShareLinksService.updateExpiry,
    RevokeShareLinkFn revokeLink = ShareLinksService.revoke,
    ResolveShareUrlFn resolveUrl = ShareLinksService.resolveUrl,
    Stream<FileEvent>? events,
  }) : _listLinks = listLinks,
       _createLink = createLink,
       _updateExpiry = updateExpiry,
       _revokeLink = revokeLink,
       _resolveUrl = resolveUrl {
    final source = events ?? EventsService.instance.events;
    _eventSub = source.listen(_onEvent);
  }

  /// Device serial when scoped to one item; null for account-wide listing.
  final String? deviceSerial;

  /// Canonical file or folder path when scoped to one item; null otherwise.
  final String? relPath;

  /// Current account's username; when an admin views links created by others,
  /// only different usernames are surfaced as `createdBy`.
  final String? selfUsername;

  final ListShareLinksFn _listLinks;
  final CreateShareLinkFn _createLink;
  final UpdateShareLinkExpiryFn _updateExpiry;
  final RevokeShareLinkFn _revokeLink;
  final ResolveShareUrlFn _resolveUrl;
  StreamSubscription<FileEvent>? _eventSub;

  /// Raw share links returned by the Quark, newest first.
  List<ShareLink> get links => List.unmodifiable(_links);
  List<ShareLink> _links = const [];

  /// Mapped package items ready for `ShareLinksCard` or `ShareSheet`.
  List<ShareLinkItem> toItems({DateTime? now}) => [
    for (final link in _links)
      ShareLinkItem(
        id: link.id,
        url: _resolveUrl(link.path).toString(),
        name: link.name,
        location: link.relPath,
        isDir: link.isDir,
        hasPassword: link.hasPassword,
        expiryText: formatShareLinkExpiry(
          expiresAt: link.expiresAt,
          expired: link.expired,
          now: now,
        ),
        isExpired:
            link.expired ||
            (link.expiresAt != null &&
                !link.expiresAt!.isAfter(now ?? DateTime.now())),
        accessCount: link.accessCount,
        createdBy:
            link.createdByUsername.isNotEmpty &&
                link.createdByUsername != selfUsername
            ? link.createdByUsername
            : null,
      ),
  ];

  /// Whether at least one load has succeeded.
  bool get hasLoaded => _hasLoaded;
  bool _hasLoaded = false;

  /// Whether a list load is currently running.
  bool get isLoading => _isLoading;
  bool _isLoading = false;

  /// Whether a new link is being created.
  bool get isCreating => _isCreating;
  bool _isCreating = false;

  /// IDs of share links currently being extended or revoked.
  Set<int> get busyIds => Set.unmodifiable(_busyIds);
  final Set<int> _busyIds = {};

  /// Last load error, if any; cleared once a load succeeds.
  Object? get error => _error;
  Object? _error;

  void _onEvent(FileEvent event) {
    if (event.kind != 'share_links_changed' && event.kind != 'resync') return;
    if (!_hasLoaded) return;
    unawaited(load(silent: true));
  }

  /// Loads share links from the Quark. When [silent] is true, existing links
  /// stay visible while refreshing and transient errors are swallowed.
  Future<void> load({bool silent = false}) async {
    if (!silent) {
      _isLoading = true;
      _error = null;
      notifyListeners();
    }
    try {
      final fetched = await _listLinks(
        deviceSerial: deviceSerial,
        relPath: relPath,
      );
      _links = fetched;
      _hasLoaded = true;
      _error = null;
    } catch (err) {
      if (!silent) _error = err;
    } finally {
      if (!silent) _isLoading = false;
      notifyListeners();
    }
  }

  /// Creates a new link for the scoped [deviceSerial]/[relPath] with [expiry]
  /// and optional [password]. Returns the created URL on success or the error.
  Future<({String? url, Object? error})> create({
    required ShareLinkExpiry expiry,
    String? password,
  }) async {
    final targetPath = relPath;
    if (targetPath == null || targetPath.isEmpty || _isCreating) {
      return (url: null, error: null);
    }
    _isCreating = true;
    notifyListeners();
    try {
      final created = await _createLink(
        deviceSerial: deviceSerial ?? '',
        relPath: targetPath,
        expiresInSeconds: expiry.seconds,
        password: password,
      );
      _links = [created, ..._links.where((l) => l.id != created.id)];
      _hasLoaded = true;
      return (url: _resolveUrl(created.path).toString(), error: null);
    } catch (err) {
      return (url: null, error: err);
    } finally {
      _isCreating = false;
      notifyListeners();
    }
  }

  /// Extends or changes link [id]'s expiry to [expiry]. Returns null on
  /// success or the error.
  Future<Object?> extend(int id, ShareLinkExpiry expiry) async {
    if (_busyIds.contains(id)) return null;
    _busyIds.add(id);
    notifyListeners();
    try {
      final updated = await _updateExpiry(
        id: id,
        expiresInSeconds: expiry.seconds,
      );
      _links = [for (final link in _links) link.id == id ? updated : link];
      return null;
    } catch (err) {
      return err;
    } finally {
      _busyIds.remove(id);
      notifyListeners();
    }
  }

  /// Revokes link [id] immediately. Returns null on success or the error.
  Future<Object?> revoke(int id) async {
    if (_busyIds.contains(id)) return null;
    _busyIds.add(id);
    notifyListeners();
    try {
      await _revokeLink(id);
      _links = _links.where((link) => link.id != id).toList();
      return null;
    } catch (err) {
      return err;
    } finally {
      _busyIds.remove(id);
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    super.dispose();
  }
}
