import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/playlist_io_models.dart';
import '../theme/quark_tokens.dart';

/// Plain-language result dialog shown after importing a playlist file,
/// reporting how many songs matched this Quark's library and listing any songs
/// that were not found (#3001).
///
/// The widget is purely presentational: pass a [PlaylistIoImportSummary] and
/// handle [onClose] and optional [onOpenPlaylist].
///
/// Key prefixes: `playlist_io_result_dialog` on the dialog,
/// `playlist_io_result_summary` on the plain match sentence,
/// `playlist_io_result_missing_<index>` on each unmatched song row,
/// `playlist_io_result_open` on "Open playlist", and
/// `playlist_io_result_close` on "Done".
///
/// ```dart
/// PlaylistIoResultDialog(
///   summary: summary,
///   onOpenPlaylist: openPlaylist,
///   onClose: closeDialog,
/// );
/// ```
class PlaylistIoResultDialog extends StatelessWidget {
  /// Creates an import result dialog for [summary].
  const PlaylistIoResultDialog({
    required this.summary,
    required this.onClose,
    this.onOpenPlaylist,
    super.key,
  });

  /// Match counts and any unmatched song details from the import.
  final PlaylistIoImportSummary summary;

  /// Called when the user taps "Open playlist". Null hides that action.
  final VoidCallback? onOpenPlaylist;

  /// Called when the user taps "Done".
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final breakdown = _matchBreakdown(summary);

    return AlertDialog(
      key: const ValueKey('playlist_io_result_dialog'),
      title: Text(
        'Imported "${summary.playlistName}"',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    summary.unmatchedCount == 0
                        ? QuarkIcons.check_circle_outline
                        : QuarkIcons.warning_amber,
                    size: 20,
                    color: summary.unmatchedCount == 0
                        ? tokens.success
                        : tokens.warning,
                  ),
                  SizedBox(width: tokens.spacingSm),
                  Expanded(
                    child: Text(
                      summary.summaryLine,
                      key: const ValueKey('playlist_io_result_summary'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              if (breakdown != null) ...[
                SizedBox(height: tokens.spacingXs),
                Text(
                  breakdown,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
              ],
              if (summary.missingEntries.isNotEmpty) ...[
                SizedBox(height: tokens.spacingMd),
                Text(
                  'Not found on this Quark',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
                SizedBox(height: tokens.spacingXs),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: tokens.sidebar,
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                      border: Border.all(color: tokens.border),
                    ),
                    child: ListView.separated(
                      shrinkWrap: true,
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacingSm,
                        vertical: tokens.spacingXs,
                      ),
                      itemCount: summary.missingEntries.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final item = summary.missingEntries[index];
                        final label = item.artist.isNotEmpty
                            ? '${item.artist} — ${item.title}'
                            : item.title;
                        final detail = item.reason.isNotEmpty
                            ? item.reason
                            : item.rawPath;
                        return Padding(
                          key: ValueKey('playlist_io_result_missing_$index'),
                          padding: EdgeInsets.symmetric(
                            vertical: tokens.spacingXs,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                label,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              if (detail.isNotEmpty)
                                Text(
                                  detail,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: tokens.mutedForeground,
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (onOpenPlaylist != null)
          TextButton(
            key: const ValueKey('playlist_io_result_open'),
            onPressed: onOpenPlaylist,
            child: const Text('Open playlist'),
          ),
        FilledButton(
          key: const ValueKey('playlist_io_result_close'),
          onPressed: onClose,
          child: const Text('Done'),
        ),
      ],
    );
  }
}

String? _matchBreakdown(PlaylistIoImportSummary summary) {
  final parts = <String>[
    if (summary.matchedExact > 0) '${summary.matchedExact} by path',
    if (summary.matchedRelocated > 0) '${summary.matchedRelocated} moved',
    if (summary.matchedByTags > 0) '${summary.matchedByTags} by song info',
    if (summary.skippedRemote > 0)
      '${summary.skippedRemote} remote '
          '${summary.skippedRemote == 1 ? 'link' : 'links'} skipped',
  ];
  if (parts.isEmpty) return null;
  return parts.join(' · ');
}
