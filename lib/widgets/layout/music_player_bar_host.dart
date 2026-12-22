import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Puts the [MusicMiniPlayer] bar under every page while [player] has a
/// track (#4764). It sits above the router, in the app's builder, so the
/// bar and the music outlive whatever page is open.
///
/// The bar stays out of the way of the full player, which already shows
/// everything it would, and of the on-screen keyboard. While it shows, the
/// page above it is told the bottom safe area is taken, since the bar keeps
/// clear of it itself. Tapping the bar calls [onOpen] with the track, for
/// the app to open the full player on it.
class MusicPlayerBarHost extends StatelessWidget {
  /// Shows [child] with [player]'s bar under it.
  const MusicPlayerBarHost({
    required this.player,
    required this.onOpen,
    required this.child,
    super.key,
  });

  /// The app's player.
  final MusicPlayerController player;

  /// Opens the full player on a track.
  final ValueChanged<MusicTrack> onOpen;

  /// The app's pages.
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: player,
    builder: (context, _) {
      final media = MediaQuery.of(context);
      final track = player.track;
      final book = player.audiobook;
      final visible =
          track != null && !player.isViewOpen && media.viewInsets.bottom == 0;
      // The same widgets whether or not the bar shows, so the pages keep
      // their state as it comes and goes.
      return Column(
        children: [
          Expanded(
            child: MediaQuery(
              data: visible ? media.removePadding(removeBottom: true) : media,
              child: child,
            ),
          ),
          if (visible)
            // Above the router there is no overlay for the tooltips, which
            // show above the bar, so outside it.
            Overlay.wrap(
              alwaysSizeToContent: true,
              clipBehavior: Clip.none,
              child: MusicMiniPlayer(
                key: const ValueKey('music_player_bar'),
                title: book != null && book.title.isNotEmpty
                    ? book.title
                    : track.title,
                subtitle: book != null && book.authorLine.isNotEmpty
                    ? book.authorLine
                    : track.artist,
                isPlaying: player.isPlaying,
                isLoading: player.loading,
                error: player.error,
                progress: player.progress,
                coverBuilder: book != null
                    ? (book.hasCover
                          ? (_) => BookCoverImage(
                              path: book.relPath,
                              serial: book.deviceSerial,
                              version: book.coverVersion,
                            )
                          : null)
                    : track.hasCover
                    ? MusicCover.builder(track.relPath, track.serial)
                    : null,
                onPlayPause: player.togglePlay,
                onNext: player.queue.hasNext ? player.next : null,
                onOpen: () => onOpen(track),
                onClose: player.close,
              ),
            ),
        ],
      );
    },
  );
}
