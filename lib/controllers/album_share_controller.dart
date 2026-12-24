import 'package:flutter/foundation.dart';
import 'package:quark/models/album_share.dart';
import 'package:quark/models/path_grant.dart';
import 'package:quark/services/album_service.dart';
import 'package:quark/services/sharing_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// State behind the photo album share dialog (#1952): loads who the album is
/// shared with and the active household accounts it can be shared with, and
/// applies share, role-change, and stop-sharing actions.
class AlbumShareController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller for [albumId] owned by [selfUsername].
  AlbumShareController({
    required this.albumId,
    this.selfUsername,
    Future<AlbumShares> Function(int albumId) listShares =
        AlbumService.listAlbumShares,
    Future<AlbumShares> Function(
          int albumId, {
          required int userId,
          String role,
        })
        setShare =
        AlbumService.setAlbumShare,
    Future<AlbumShares> Function(int albumId, {required int userId})
        revokeShare =
        AlbumService.revokeAlbumShare,
    Future<SharePrincipals> Function() listPrincipals =
        SharingService.principals,
  }) : _listShares = listShares,
       _setShare = setShare,
       _revokeShare = revokeShare,
       _listPrincipals = listPrincipals;

  /// The album being shared.
  final int albumId;

  /// The owner's own username, excluded from the list of household people.
  final String? selfUsername;

  final Future<AlbumShares> Function(int albumId) _listShares;
  final Future<AlbumShares> Function(
    int albumId, {
    required int userId,
    String role,
  })
  _setShare;
  final Future<AlbumShares> Function(int albumId, {required int userId})
  _revokeShare;
  final Future<SharePrincipals> Function() _listPrincipals;

  List<AlbumShare>? _shares;
  List<({int id, String username})> _users = const [];
  Object? _error;
  final Set<int> _busyUserIds = {};
  int _generation = 0;

  /// Whether the initial share list has loaded.
  bool get hasLoaded => _shares != null;

  /// Raw error from the last load, or null.
  Object? get error => _error;

  /// Account IDs with a share or revoke request currently in flight.
  Set<int> get busyUserIds => Set.unmodifiable(_busyUserIds);

  /// Current recipients mapped onto the package widget's model.
  List<AlbumShareEntry> get shares => [
    for (final share in _shares ?? const <AlbumShare>[]) share.toEntry(),
  ];

  /// Household accounts that can still be added (excludes the owner and anyone
  /// already shared with).
  List<AlbumSharePerson> get availablePeople {
    final sharedIds = {
      for (final share in _shares ?? const <AlbumShare>[]) share.userId,
    };
    return [
      for (final user in _users)
        if (user.username != selfUsername && !sharedIds.contains(user.id))
          AlbumSharePerson(id: user.id, username: user.username),
    ];
  }

  /// Loads current shares and household accounts in parallel.
  Future<void> load() async {
    final generation = ++_generation;
    notifyListeners();
    try {
      final results = await Future.wait<Object>([
        _listShares(albumId),
        _listPrincipals(),
      ]);
      if (!_isCurrent(generation)) return;
      _shares = (results[0] as AlbumShares).shares;
      _users = (results[1] as SharePrincipals).users;
      _error = null;
    } catch (error) {
      if (!_isCurrent(generation)) return;
      _error = error;
    } finally {
      if (_isCurrent(generation)) notifyListeners();
    }
  }

  /// Shares the album with [userId] at [role], or changes their role. Returns
  /// null on success or the raw error on failure.
  Future<Object?> share(int userId, AlbumShareRole role) => _mutate(
    userId,
    () => _setShare(albumId, userId: userId, role: role.apiValue),
  );

  /// Stops sharing the album with [userId]. Returns null on success or the raw
  /// error on failure.
  Future<Object?> revoke(int userId) =>
      _mutate(userId, () => _revokeShare(albumId, userId: userId));

  Future<Object?> _mutate(
    int userId,
    Future<AlbumShares> Function() request,
  ) async {
    if (_busyUserIds.contains(userId)) return null;
    _busyUserIds.add(userId);
    notifyListeners();
    try {
      final updated = await request();
      if (!isDisposed) {
        _generation++;
        _shares = updated.shares;
        _error = null;
      }
      return null;
    } catch (error) {
      return error;
    } finally {
      _busyUserIds.remove(userId);
      notifyListeners();
    }
  }

  bool _isCurrent(int generation) => !isDisposed && generation == _generation;
}
