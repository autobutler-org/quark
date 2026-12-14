import 'package:flutter/foundation.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart' show ChapterItem;

/// Reads a video's chapters; see [PlaybackPositionService.chapters].
typedef LoadChapters =
    Future<List<ChapterItem>> Function(String relPath, {String? serial});

/// The chapters of one video, from the chapter file beside it on the Quark.
///
/// It knows nothing of the player: the page marks [chapters] on the seek bar
/// and seeks to the one the user picks. A failed [load] leaves no chapters
/// and keeps the [error] for the chapter list to show; it never interrupts
/// playback.
class VideoChaptersController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for the video at [relPath] on [serial].
  VideoChaptersController({
    required this.relPath,
    this.serial,
    LoadChapters load = PlaybackPositionService.chapters,
  }) : _load = load;

  /// The video's files-relative path.
  final String relPath;

  /// The video's device; null is the internal drive.
  final String? serial;

  final LoadChapters _load;

  /// The chapters, in start order; empty until [load] finds some.
  List<ChapterItem> get chapters => _chapters;
  List<ChapterItem> _chapters = const [];

  /// Whether [load] has not finished.
  bool get isLoading => _isLoading;
  bool _isLoading = true;

  /// Why the chapters could not be read; null when they were.
  Object? get error => _error;
  Object? _error;

  /// Reads the chapters.
  Future<void> load() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      _chapters = await _load(relPath, serial: serial);
    } catch (e) {
      _chapters = const [];
      _error = e;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }
}
