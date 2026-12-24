import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/playlist_io_models.dart';
import '../theme/quark_tokens.dart';

/// Modal dialog letting the user pick a playlist export format (`.m3u8`,
/// `.pls`, `.xspf`) and trigger a download (#3001).
///
/// The widget is purely presentational: the caller owns [selectedFormat],
/// [isExporting], and [error], and handles [onFormatChanged], [onExport], and
/// [onCancel].
///
/// Key prefixes: `playlist_io_export_dialog` on the dialog,
/// `playlist_io_export_option_<id>` on each format radio tile,
/// `playlist_io_export_cancel` on Cancel, and `playlist_io_export_confirm` on
/// Download.
///
/// ```dart
/// PlaylistIoExportDialog(
///   playlistName: 'Road Trip',
///   selectedFormat: 'm3u8',
///   onFormatChanged: setFormat,
///   onExport: startDownload,
///   onCancel: closeDialog,
/// );
/// ```
class PlaylistIoExportDialog extends StatelessWidget {
  /// Creates an export format dialog for [playlistName].
  const PlaylistIoExportDialog({
    required this.playlistName,
    required this.selectedFormat,
    required this.onFormatChanged,
    required this.onExport,
    required this.onCancel,
    this.options = defaultPlaylistExportOptions,
    this.isExporting = false,
    this.error,
    super.key,
  });

  /// Display name of the playlist being exported.
  final String playlistName;

  /// Currently selected format identifier (matching one of [options]).
  final String selectedFormat;

  /// Available export format choices.
  final List<PlaylistIoExportFormatOption> options;

  /// True while the export file is being fetched or saved.
  final bool isExporting;

  /// Optional plain error sentence composed by the app when an export failed.
  final String? error;

  /// Called with the newly selected format identifier.
  final ValueChanged<String> onFormatChanged;

  /// Called when the user taps Download.
  final VoidCallback onExport;

  /// Called when the user taps Cancel.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return AlertDialog(
      key: const ValueKey('playlist_io_export_dialog'),
      title: Text(
        'Export "$playlistName"',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RadioGroup<String>(
                groupValue: selectedFormat,
                onChanged: (value) {
                  if (!isExporting && value != null) {
                    onFormatChanged(value);
                  }
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final option in options)
                      RadioListTile<String>(
                        key: ValueKey('playlist_io_export_option_${option.id}'),
                        value: option.id,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${option.label} (${option.extensionLabel})',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        subtitle: Text(
                          option.description,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: tokens.mutedForeground,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (error != null && error!.isNotEmpty) ...[
                SizedBox(height: tokens.spacingSm),
                Text(
                  error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('playlist_io_export_cancel'),
          onPressed: isExporting ? null : onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          key: const ValueKey('playlist_io_export_confirm'),
          onPressed: isExporting ? null : onExport,
          icon: isExporting
              ? const QuarkLoader(size: 16)
              : const Icon(QuarkIcons.download_outlined, size: 18),
          label: const Text('Download'),
        ),
      ],
    );
  }
}
