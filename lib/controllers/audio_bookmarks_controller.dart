import 'package:flutter/foundation.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart' show MusicBookmarkItem;

/// Reads an audio file's bookmarks; see [PlaybackPositionService.bookmarks].
typedef LoadBookmarks =
    Future<List<MusicBookmarkItem>> Function(String relPath, {String? serial});

/// Stores a bookmark; see [PlaybackPositionService.addBookmark].
typedef AddBookmark =
    Future<MusicBookmarkItem> Function(
      String relPath, {
      String? serial,
      required Duration position,
      String note,
    });

/// Deletes a bookmark; see [PlaybackPositionService.deleteBookmark].
typedef DeleteBookmark = Future<void> Function(int id);

/// The signed-in account's bookmarks in one long audio file, an audiobook's
/// (#4931), kept on the Quark so they follow the account to any device.
///
/// It knows nothing of the player: the page seeks to the bookmark the user
/// picks and passes the position to [add]. A failed [load] or [delete]
/// keeps the [error] for the list to show, [deleteFailed] saying which; a
/// failed [add] throws, for the dialog that asked for it to show.
class AudioBookmarksController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for the file at [relPath] on [serial].
  AudioBookmarksController({
    required this.relPath,
    this.serial,
    LoadBookmarks load = PlaybackPositionService.bookmarks,
    AddBookmark add = PlaybackPositionService.addBookmark,
    DeleteBookmark delete = PlaybackPositionService.deleteBookmark,
  }) : _load = load,
       _add = add,
       _delete = delete;

  /// The file's files-relative path.
  final String relPath;

  /// The file's device; null is the internal drive.
  final String? serial;

  final LoadBookmarks _load;
  final AddBookmark _add;
  final DeleteBookmark _delete;

  /// The bookmarks, in position order; empty until [load] finds some.
  List<MusicBookmarkItem> get bookmarks => _bookmarks;
  List<MusicBookmarkItem> _bookmarks = const [];

  /// Whether [load] has not finished.
  bool get isLoading => _isLoading;
  bool _isLoading = true;

  /// Whether a [delete] is out.
  bool get isDeleting => _isDeleting;
  bool _isDeleting = false;

  /// Why the bookmarks could not be read, or one deleted; null otherwise.
  Object? get error => _error;
  Object? _error;

  /// Whether [error] is from a [delete] rather than from [load].
  bool get deleteFailed => _deleteFailed;
  bool _deleteFailed = false;

  /// Reads the bookmarks.
  Future<void> load() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      _bookmarks = await _load(relPath, serial: serial);
      _deleteFailed = false;
    } catch (e) {
      _bookmarks = const [];
      _error = e;
      _deleteFailed = false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Bookmarks [position] with [note] and adds it to [bookmarks] in its
  /// place. Throws when the Quark refuses it.
  Future<void> add(Duration position, String note) async {
    final added = await _add(
      relPath,
      serial: serial,
      position: position,
      note: note,
    );
    _bookmarks = [..._bookmarks, added]
      ..sort((a, b) {
        final byPosition = a.position.compareTo(b.position);
        return byPosition != 0 ? byPosition : a.id.compareTo(b.id);
      });
    notifyListeners();
  }

  /// Deletes [bookmark]. One already gone from the Quark leaves the list too.
  Future<void> delete(MusicBookmarkItem bookmark) async {
    _isDeleting = true;
    _error = null;
    notifyListeners();
    try {
      try {
        await _delete(bookmark.id);
      } on ApiException catch (e) {
        if (e.statusCode != 404) rethrow;
      }
      _bookmarks = _bookmarks.where((b) => b.id != bookmark.id).toList();
    } catch (e) {
      _error = e;
      _deleteFailed = true;
    } finally {
      _isDeleting = false;
      notifyListeners();
    }
  }
}
