import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_chip.dart';
import '../layout/quark_bar_icon_button.dart';
import '../theme/quark_tokens.dart';

/// The remote for photos showing on a TV: which TV, the photo on it, and
/// previous, pause, next and stop.
///
/// It holds no state and moves nothing itself: the caller passes what the TV
/// shows and is told about every press through a callback.
///
/// Key prefixes: `cast_remote` on the whole remote, `cast_remote_position`,
/// `cast_remote_previous`, `cast_remote_play_pause`, `cast_remote_next`,
/// `cast_remote_stop`, and `cast_remote_error` on the error.
///
/// ```dart
/// CastRemote(
///   targetName: cast.targetName,
///   image: MemoryImage(bytes),
///   isPlaying: cast.playing,
///   position: cast.position,
///   count: cast.count,
///   onPlayPause: controller.togglePlaying,
///   onPrevious: controller.previous,
///   onNext: controller.next,
///   onStop: controller.stop,
/// );
/// ```
class CastRemote extends StatelessWidget {
  /// Creates the remote for the TV called [targetName].
  const CastRemote({
    required this.targetName,
    required this.image,
    required this.isPlaying,
    required this.position,
    required this.count,
    required this.onPlayPause,
    required this.onPrevious,
    required this.onNext,
    required this.onStop,
    this.error,
    super.key,
  });

  /// What the TV calls itself.
  final String targetName;

  /// The photo on the TV, or null while it loads.
  final ImageProvider? image;

  /// Whether the TV moves on by itself; the pause button shows play when it
  /// does not.
  final bool isPlaying;

  /// The place of the photo on the TV, zero-based.
  final int position;

  /// How many photos are being cast.
  final int count;

  /// Why the last press did nothing, written by the caller, or null.
  final String? error;

  /// Pauses or resumes.
  final VoidCallback onPlayPause;

  /// Shows the previous photo.
  final VoidCallback onPrevious;

  /// Shows the next photo.
  final VoidCallback onNext;

  /// Ends the cast.
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final text = Theme.of(context).textTheme;
    final image = this.image;
    final error = this.error;
    return Padding(
      key: const ValueKey('cast_remote'),
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Text(
            'Casting to $targetName',
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: text.titleMedium?.copyWith(color: tokens.foreground),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: image == null
                  ? Icon(
                      QuarkIcons.cast_connected,
                      size: 64,
                      color: tokens.foreground,
                    )
                  : Image(
                      image: image,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      semanticLabel: 'The photo on the TV',
                    ),
            ),
          ),
          Text(
            '${position + 1} / $count',
            key: const ValueKey('cast_remote_position'),
            style: text.bodyMedium?.copyWith(color: tokens.foreground),
          ),
          if (error != null)
            Padding(
              key: const ValueKey('cast_remote_error'),
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(color: tokens.error),
              ),
            ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              QuarkBarIconButton(
                key: const ValueKey('cast_remote_previous'),
                icon: QuarkIcons.skip_previous,
                tooltip: 'Previous',
                onPressed: count > 1 ? onPrevious : null,
              ),
              QuarkBarIconButton(
                key: const ValueKey('cast_remote_play_pause'),
                icon: isPlaying ? QuarkIcons.pause : QuarkIcons.play_arrow,
                tooltip: isPlaying ? 'Pause' : 'Play',
                onPressed: onPlayPause,
              ),
              QuarkBarIconButton(
                key: const ValueKey('cast_remote_next'),
                icon: QuarkIcons.skip_next,
                tooltip: 'Next',
                onPressed: count > 1 ? onNext : null,
              ),
              QuarkBarChip(
                key: const ValueKey('cast_remote_stop'),
                icon: QuarkIcons.stop,
                label: 'Stop casting',
                keepLabel: true,
                onPressed: onStop,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
