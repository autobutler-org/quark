import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/guest_upload_link.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/guest_upload_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef ListGuestUploadLinksFn =
    Future<GuestUploadLinksResult> Function(int albumId);
typedef CreateGuestUploadLinkFn =
    Future<GuestUploadLink> Function(
      int albumId, {
      required int expiresInSeconds,
      String? deviceSerial,
      String? relPath,
      int? maxUploads,
      int? maxBytes,
    });
typedef UpdateGuestUploadExpiryFn =
    Future<GuestUploadLink> Function(
      int albumId, {
      required int linkId,
      required int expiresInSeconds,
    });
typedef RevokeGuestUploadLinkFn =
    Future<void> Function(int albumId, {required int linkId});
typedef ResolveGuestUploadUrlFn = Uri Function(String path);

/// Coordinates listing, creating, extending, and revoking write-only guest
/// upload links for one photo album (#4183).
///
/// Subscribes to `share_links_changed`, `albums_changed`, and `resync` events
/// so new guest uploads and link changes on other devices appear live without
/// a manual refresh. Service calls default to [GuestUploadService]; tests pass
/// fakes without mocking.
class GuestUploadController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller for [albumId].
  GuestUploadController({
    required this.albumId,
    ListGuestUploadLinksFn listLinks = GuestUploadService.list,
    CreateGuestUploadLinkFn createLink = GuestUploadService.create,
    UpdateGuestUploadExpiryFn updateExpiry = GuestUploadService.updateExpiry,
    RevokeGuestUploadLinkFn revokeLink = GuestUploadService.revoke,
    ResolveGuestUploadUrlFn resolveUrl = GuestUploadService.resolveUrl,
    Stream<FileEvent>? events,
  }) : _listLinks = listLinks,
       _createLink = createLink,
       _updateExpiry = updateExpiry,
       _revokeLink = revokeLink,
       _resolveUrl = resolveUrl {
    final source = events ?? EventsService.instance.events;
    _eventSub = source.listen(_onEvent);
  }

  /// The album whose guest upload links this controller manages.
  final int albumId;

  final ListGuestUploadLinksFn _listLinks;
  final CreateGuestUploadLinkFn _createLink;
  final UpdateGuestUploadExpiryFn _updateExpiry;
  final RevokeGuestUploadLinkFn _revokeLink;
  final ResolveGuestUploadUrlFn _resolveUrl;
  StreamSubscription<FileEvent>? _eventSub;

  /// Raw guest upload links returned by the Quark, newest first.
  List<GuestUploadLink> get links => List.unmodifiable(_links);
  List<GuestUploadLink> _links = const [];

  /// Default folder path suggested when creating a new guest upload link.
  String get defaultFolder => _defaultFolder;
  String _defaultFolder = '';

  /// Mapped package items ready for `GuestUploadSheet`.
  List<GuestUploadLinkItem> toItems({DateTime? now}) => [
    for (final link in _links)
      link.toItem(url: _resolveUrl(link.path).toString(), now: now),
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

  /// IDs of links currently being extended or revoked.
  Set<int> get busyIds => Set.unmodifiable(_busyIds);
  final Set<int> _busyIds = {};

  /// Last load error, if any; cleared once a load succeeds.
  Object? get error => _error;
  Object? _error;

  void _onEvent(FileEvent event) {
    if (event.kind != 'share_links_changed' &&
        event.kind != 'albums_changed' &&
        event.kind != 'resync') {
      return;
    }
    if (!_hasLoaded) return;
    unawaited(load(silent: true));
  }

  /// Loads the album's guest upload links from the Quark. When [silent] is
  /// true, existing rows stay visible while refreshing and transient errors
  /// are swallowed.
  Future<void> load({bool silent = false}) async {
    if (!silent) {
      _isLoading = true;
      _error = null;
      notifyListeners();
    }
    try {
      final fetched = await _listLinks(albumId);
      _links = fetched.items;
      _defaultFolder = fetched.defaultFolder;
      _hasLoaded = true;
      _error = null;
    } catch (err) {
      if (!silent) _error = err;
    } finally {
      if (!silent) _isLoading = false;
      notifyListeners();
    }
  }

  /// Creates a new guest upload link with [expiry], optional [relPath], and
  /// photo [limit]. Returns the created URL on success or the raw error.
  Future<({String? url, Object? error})> create({
    required ShareLinkExpiry expiry,
    String? relPath,
    GuestUploadLimit limit = GuestUploadLimit.twoHundred,
  }) async {
    if (_isCreating) return (url: null, error: null);
    _isCreating = true;
    notifyListeners();
    try {
      final created = await _createLink(
        albumId,
        expiresInSeconds: expiry.seconds,
        relPath: relPath,
        maxUploads: limit.count,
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

  /// Extends or changes link [linkId]'s expiry to [expiry]. Returns null on
  /// success or the raw error.
  Future<Object?> extend(int linkId, ShareLinkExpiry expiry) async {
    if (_busyIds.contains(linkId)) return null;
    _busyIds.add(linkId);
    notifyListeners();
    try {
      final updated = await _updateExpiry(
        albumId,
        linkId: linkId,
        expiresInSeconds: expiry.seconds,
      );
      _links = [for (final link in _links) link.id == linkId ? updated : link];
      return null;
    } catch (err) {
      return err;
    } finally {
      _busyIds.remove(linkId);
      notifyListeners();
    }
  }

  /// Revokes link [linkId] immediately. Returns null on success or the error.
  Future<Object?> revoke(int linkId) async {
    if (_busyIds.contains(linkId)) return null;
    _busyIds.add(linkId);
    notifyListeners();
    try {
      await _revokeLink(albumId, linkId: linkId);
      _links = _links.where((link) => link.id != linkId).toList();
      return null;
    } catch (err) {
      return err;
    } finally {
      _busyIds.remove(linkId);
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    super.dispose();
  }
}
