import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// Floating button shown at the bottom of `MusicLyricsView` when the listener
/// manually scrolls away from synced lyrics, returning focus to the line being
/// sung.
///
/// Key prefixes: `music_lyrics_resume_follow` on the button.
class MusicLyricsResumePill extends StatelessWidget {
  /// Creates the button that calls [onPressed] to resume following playback.
  const MusicLyricsResumePill({required this.onPressed, super.key});

  /// Called when the listener asks to jump back to the current line.
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return FilledButton.icon(
      key: const ValueKey('music_lyrics_resume_follow'),
      onPressed: onPressed,
      icon: const Icon(QuarkIcons.music_note, size: 18),
      label: const Text('Back to current line'),
      style: FilledButton.styleFrom(
        backgroundColor: tokens.primary,
        foregroundColor: tokens.primaryForeground,
        minimumSize: const Size(
          kMinInteractiveDimension,
          kMinInteractiveDimension,
        ),
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
        shape: const StadiumBorder(),
      ),
    );
  }
}
