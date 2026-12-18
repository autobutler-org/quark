import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/models/audiobook_manifest.dart';
import 'package:quark/pages/audio_player_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/layout/file_viewer_unavailable.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Fetches the playback manifest for an audiobook at [relPath] on [serial].
typedef LoadAudiobookFn =
    Future<AudiobookManifest> Function(String relPath, {String? serial});

/// The page at `/listen/<path>`: opens a single-file audiobook (`.m4b` or
/// audio file) or a one-book-per-folder audiobook in [AudioPlayerPage] (#4932).
///
/// It fetches the audiobook's manifest first — title, tracks, and unified
/// chapters — showing a loader while waiting and [FileViewerUnavailable] when
/// the Quark refuses or the book has gone. Closing returns to `?from=` or the
/// book's containing folder.
class AudiobookPlayerPage extends StatefulWidget {
  /// Opens the audiobook at [filePath] on [deviceSerial].
  const AudiobookPlayerPage({
    required this.filePath,
    this.deviceSerial = '',
    this.loadAudiobook = PlaybackPositionService.audiobook,
    this.player,
    this.onClose,
    super.key,
  });

  /// Files-relative path to the audiobook file or folder.
  final String filePath;

  /// The drive the book is on; empty for built-in storage.
  final String deviceSerial;

  /// Loads the manifest; injectable for tests.
  final LoadAudiobookFn loadAudiobook;

  /// The player; the app's own when null.
  final MusicPlayerController? player;

  /// Optional override when closed; defaults to leaving via [AppRoutes.leaveFile].
  final VoidCallback? onClose;

  @override
  State<AudiobookPlayerPage> createState() => _AudiobookPlayerPageState();
}

class _AudiobookPlayerPageState extends State<AudiobookPlayerPage> {
  late final String _fallbackName = widget.filePath.split('/').last;
  late final String? _serial = widget.deviceSerial.isEmpty
      ? null
      : widget.deviceSerial;
  late final Future<AudiobookManifest> _manifest = widget.loadAudiobook(
    widget.filePath,
    serial: _serial,
  );
  bool _closed = false;

  void _close() {
    if (_closed) return;
    _closed = true;
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose();
      return;
    }
    Router.neglect(
      context,
      () => context.go(
        AppRoutes.leaveFile(
          context,
          widget.filePath,
          serial: widget.deviceSerial,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = FutureBuilder<AudiobookManifest>(
      future: _manifest,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return FileViewerUnavailable(
            name: _fallbackName,
            error: snapshot.error,
            onClose: _close,
          );
        }
        final manifest = snapshot.data;
        if (manifest == null) {
          return FileViewerChrome(
            name: _fallbackName,
            onClose: _close,
            body: const Center(child: QuarkLoader()),
          );
        }
        final firstRelPath = manifest.tracks.isNotEmpty
            ? manifest.tracks.first.relPath
            : manifest.relPath;
        return AudioPlayerPage(
          url: FilesService.constructMediaUrl(
            firstRelPath,
            serial: manifest.serialOrNull,
          ),
          name: manifest.title.isNotEmpty ? manifest.title : _fallbackName,
          audiobook: manifest,
          player: widget.player,
          onClose: _close,
        );
      },
    );
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: page,
    );
  }
}
