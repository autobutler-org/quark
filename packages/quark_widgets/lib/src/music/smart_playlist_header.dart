import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// Header above the evaluated tracks of a smart playlist showing its
/// plain-English rule summary, matching song count, and actions (#3001).
///
/// Purely presentational: receives [ruleSummary], [totalCount], [disabled],
/// and callbacks for every action.
///
/// Key prefixes: `smart_playlist_header`, `smart_playlist_summary`,
/// `smart_playlist_play`, `smart_playlist_edit`, `smart_playlist_snapshot`,
/// `smart_playlist_export`, `smart_playlist_rename`, and
/// `smart_playlist_delete`.
///
/// ```dart
/// SmartPlaylistHeader(
///   ruleSummary: 'Played in the last 30 days',
///   totalCount: 42,
///   onPlay: playAll,
///   onEditRules: openEditor,
///   onSaveSnapshot: saveStaticCopy,
///   onExport: exportPlaylist,
///   onRename: renamePlaylist,
///   onDelete: deletePlaylist,
/// );
/// ```
class SmartPlaylistHeader extends StatelessWidget {
  /// Creates a header for a smart playlist detail page.
  const SmartPlaylistHeader({
    required this.ruleSummary,
    required this.totalCount,
    required this.onEditRules,
    required this.onRename,
    required this.onDelete,
    this.onPlay,
    this.onSaveSnapshot,
    this.onExport,
    this.disabled = false,
    super.key,
  });

  /// Plain-English summary of the smart playlist's active rules.
  final String ruleSummary;

  /// Total matching tracks (bounded by the smart playlist's track limit).
  final int totalCount;

  /// Plays the evaluated tracks from the top. Null disables Play.
  final VoidCallback? onPlay;

  /// Opens the plain-language rule editor.
  final VoidCallback onEditRules;

  /// Materializes the current songs into a regular static playlist.
  final VoidCallback? onSaveSnapshot;

  /// Opens the export dialog (`.m3u8`, `.pls`, `.xspf`, or `.nsp` rules).
  final VoidCallback? onExport;

  /// Opens the rename dialog.
  final VoidCallback onRename;

  /// Opens the delete confirmation dialog.
  final VoidCallback onDelete;

  /// Disables actions while a save or delete is in flight.
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final countText = totalCount == 1 ? '1 song' : '$totalCount songs';

    return Padding(
      key: const ValueKey('smart_playlist_header'),
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(QuarkIcons.tune, size: 16, color: tokens.mutedForeground),
              SizedBox(width: tokens.spacingXs),
              Expanded(
                child: Text(
                  'Auto-updated · $countText',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
              ),
            ],
          ),
          if (ruleSummary.trim().isNotEmpty) ...[
            SizedBox(height: tokens.spacingXs),
            Text(
              ruleSummary,
              key: const ValueKey('smart_playlist_summary'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: tokens.foreground,
              ),
            ),
          ],
          SizedBox(height: tokens.spacingSm),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              FilledButton.icon(
                key: const ValueKey('smart_playlist_play'),
                onPressed: disabled ? null : onPlay,
                icon: const Icon(QuarkIcons.play_arrow, size: 18),
                label: const Text('Play'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('smart_playlist_edit'),
                onPressed: disabled ? null : onEditRules,
                icon: const Icon(QuarkIcons.tune, size: 18),
                label: const Text('Edit rules'),
              ),
              if (onSaveSnapshot != null)
                OutlinedButton.icon(
                  key: const ValueKey('smart_playlist_snapshot'),
                  onPressed: disabled ? null : onSaveSnapshot,
                  icon: const Icon(QuarkIcons.playlist_add, size: 18),
                  label: const Text('Save as playlist'),
                ),
              if (onExport != null)
                OutlinedButton.icon(
                  key: const ValueKey('smart_playlist_export'),
                  onPressed: disabled ? null : onExport,
                  icon: const Icon(QuarkIcons.download_outlined, size: 18),
                  label: const Text('Export'),
                ),
              OutlinedButton.icon(
                key: const ValueKey('smart_playlist_rename'),
                onPressed: disabled ? null : onRename,
                icon: const Icon(QuarkIcons.edit_outlined, size: 18),
                label: const Text('Rename'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('smart_playlist_delete'),
                onPressed: disabled ? null : onDelete,
                icon: const Icon(QuarkIcons.delete_outline, size: 18),
                label: const Text('Delete'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
