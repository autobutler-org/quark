import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/photo_comments.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/photo_comments_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The comment counts behind the badges on a shared album's photos (#4182):
/// how many comments each album item has, and how many are new to this
/// account.
///
/// [showAlbum] names the album on screen, or null for none (All photos, or an
/// album that is not shared, which has no comments to count). Counts reload
/// on a `photo_comments_changed` event naming that album, and on `resync`. A
/// failed load keeps the counts it had: a badge is a hint, not worth an error
/// on the page.
class PhotoCommentSummariesController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller.
  PhotoCommentSummariesController({
    Future<Map<int, PhotoCommentSummary>> Function(int albumId) loadSummaries =
        PhotoCommentsService.summaries,
    Stream<FileEvent>? events,
  }) : _loadSummaries = loadSummaries {
    _eventSub = (events ?? EventsService.instance.events).listen(_onEvent);
  }

  final Future<Map<int, PhotoCommentSummary>> Function(int albumId)
  _loadSummaries;
  StreamSubscription<FileEvent>? _eventSub;
  int? _albumId;
  int _generation = 0;

  /// The counts of the album on screen, by album item id. Items with no
  /// comment and no reaction are absent.
  Map<int, PhotoCommentSummary> get summaries => _summaries;
  Map<int, PhotoCommentSummary> _summaries = const {};

  /// Counts the comments of [albumId], or clears the counts for null. Naming
  /// the album already showing does nothing.
  Future<void> showAlbum(int? albumId) async {
    if (albumId == _albumId) return;
    _albumId = albumId;
    _generation++;
    if (_summaries.isNotEmpty) {
      _summaries = const {};
      notifyListeners();
    }
    await refresh();
  }

  /// Reloads the counts of the album on screen.
  Future<void> refresh() async {
    final albumId = _albumId;
    if (albumId == null) return;
    final generation = ++_generation;
    try {
      final loaded = await _loadSummaries(albumId);
      if (isDisposed || generation != _generation) return;
      _summaries = Map.unmodifiable(loaded);
      notifyListeners();
    } catch (_) {
      // Keep what is showing.
    }
  }

  void _onEvent(FileEvent event) {
    final data = event.data;
    final mine =
        event.kind == 'photo_comments_changed' &&
        data is Map &&
        data['albumId'] == _albumId;
    if (mine || event.kind == 'resync') unawaited(refresh());
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    super.dispose();
  }
}
