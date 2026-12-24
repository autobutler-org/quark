import 'package:material_ui/material_ui.dart';

import '../../core/quark_loader.dart';
import '../../models/music_lyric_line.dart';
import '../../theme/quark_tokens.dart';

/// The step of `LyricsLookupPanel` that shows the lyrics a search found,
/// before they are kept: the lines to read, and **Save** to keep them with
/// the song. Nothing is saved until **Save** is tapped. Without [onSave] the
/// person may only read them, and a line says why.
///
/// Keys: `lyrics_lookup_preview` on the scrolling lines, `lyrics_lookup_save`
/// and `lyrics_lookup_cancel` on the buttons.
class LyricsLookupPreview extends StatelessWidget {
  /// Creates the preview of [lines].
  const LyricsLookupPreview({
    required this.lines,
    required this.service,
    this.isSaving = false,
    this.error,
    this.onSave,
    this.onCancel,
    super.key,
  });

  /// The lyrics found.
  final List<MusicLyricLine> lines;

  /// The lyrics service's name.
  final String service;

  /// Whether the lyrics are being saved.
  final bool isSaving;

  /// Why saving failed, written by the caller, or null.
  final String? error;

  /// Called when the person taps **Save**. Null leaves the lyrics to read
  /// only, as in a folder the person cannot change.
  final VoidCallback? onSave;

  /// Called when the person closes the preview without saving.
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final muted = TextStyle(color: tokens.mutedForeground);
    return Padding(
      padding: EdgeInsets.all(tokens.spacingLg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Lyrics found on $service',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          SizedBox(height: tokens.spacingXs),
          Text(
            onSave == null
                ? "You can only view this folder, so these lyrics can't be "
                      'saved with the song.'
                : 'Not saved yet. Save keeps them with this song on your '
                      'Quark.',
            style: muted,
          ),
          SizedBox(height: tokens.spacingSm),
          Expanded(
            child: SingleChildScrollView(
              key: const ValueKey('lyrics_lookup_preview'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final line in lines)
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
                      child: Text(line.text.isEmpty ? '♪' : line.text),
                    ),
                ],
              ),
            ),
          ),
          if (error != null) ...[
            SizedBox(height: tokens.spacingSm),
            Text(
              error,
              key: const ValueKey('lyrics_lookup_error'),
              style: TextStyle(color: tokens.error),
            ),
          ],
          SizedBox(height: tokens.spacingSm),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              TextButton(
                key: const ValueKey('lyrics_lookup_cancel'),
                onPressed: isSaving ? null : onCancel,
                child: Text(onSave == null ? 'Close' : 'Not now'),
              ),
              if (onSave != null)
                FilledButton(
                  key: const ValueKey('lyrics_lookup_save'),
                  onPressed: isSaving ? null : onSave,
                  child: isSaving
                      ? const QuarkLoader(size: 20)
                      : const Text('Save'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
