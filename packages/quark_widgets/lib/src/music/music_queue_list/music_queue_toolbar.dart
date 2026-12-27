import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/music_queue_shuffle_mode.dart';
import '../../theme/quark_tokens.dart';

/// Header controls at the top of [MusicQueueList] (#3000): plain-language
/// shuffle mode choices, "Shuffle again", "Undo", "Save as playlist", and any
/// inline error banner supplied by the caller.
class MusicQueueToolbar extends StatelessWidget {
  /// Creates the queue sheet toolbar.
  const MusicQueueToolbar({
    this.shuffleMode,
    this.onShuffleModeChanged,
    this.onReshuffle,
    this.canUndo = false,
    this.onUndo,
    this.onSaveAsPlaylist,
    this.savingPlaylist = false,
    this.error,
    super.key,
  });

  /// Active shuffle mode, or null to omit the play-order selector.
  final MusicQueueShuffleMode? shuffleMode;

  /// Called when the user picks a shuffle mode.
  final ValueChanged<MusicQueueShuffleMode>? onShuffleModeChanged;

  /// Called to deal a fresh mix when shuffle is active.
  final VoidCallback? onReshuffle;

  /// Whether an undoable queue edit is available.
  final bool canUndo;

  /// Called when Undo is pressed.
  final VoidCallback? onUndo;

  /// Called when "Save as playlist" is pressed.
  final VoidCallback? onSaveAsPlaylist;

  /// Whether saving the queue as a playlist is in progress.
  final bool savingPlaylist;

  /// User-facing error text built by the app's `Errors` helper, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final mode = shuffleMode;
    final onMode = onShuffleModeChanged;
    final reshuffle = onReshuffle;
    final undo = onUndo;
    final save = onSaveAsPlaylist;
    final err = error;

    final showModeRow = mode != null && onMode != null;
    final showActionsRow =
        (canUndo && undo != null) ||
        save != null ||
        (mode != null && mode.isOn && reshuffle != null);

    if (!showModeRow && !showActionsRow && err == null) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        tokens.spacingSm,
        tokens.spacingMd,
        tokens.spacingXs,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showModeRow) ...[
            Text(
              'Play order',
              style: theme.textTheme.labelMedium?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
            SizedBox(height: tokens.spacingXs),
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingXs,
              children: [
                for (final option in MusicQueueShuffleMode.values)
                  ChoiceChip(
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    key: ValueKey('music_queue_shuffle_mode_${option.name}'),
                    label: Text(option.label),
                    tooltip: option.description,
                    selected: mode == option,
                    onSelected: (selected) {
                      if (selected) onMode(option);
                    },
                  ),
              ],
            ),
          ],
          if (showActionsRow) ...[
            if (showModeRow) SizedBox(height: tokens.spacingXs),
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingXs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (mode != null && mode.isOn && reshuffle != null)
                  OutlinedButton.icon(
                    key: const ValueKey('music_queue_reshuffle'),
                    onPressed: reshuffle,
                    icon: const Icon(QuarkIcons.shuffle, size: 18),
                    label: const Text('Shuffle again'),
                  ),
                if (canUndo && undo != null)
                  TextButton.icon(
                    key: const ValueKey('music_queue_undo'),
                    onPressed: undo,
                    icon: const Icon(QuarkIcons.undo, size: 18),
                    label: const Text('Undo'),
                  ),
                if (save != null)
                  TextButton.icon(
                    key: const ValueKey('music_queue_save_playlist'),
                    onPressed: savingPlaylist ? null : save,
                    icon: savingPlaylist
                        ? const QuarkLoader(size: 16)
                        : const Icon(QuarkIcons.playlist_add, size: 18),
                    label: const Text('Save as playlist'),
                  ),
              ],
            ),
          ],
          if (err != null) ...[
            SizedBox(height: tokens.spacingXs),
            Text(
              err,
              key: const ValueKey('music_queue_error'),
              style: theme.textTheme.bodySmall?.copyWith(color: tokens.error),
            ),
          ],
        ],
      ),
    );
  }
}
