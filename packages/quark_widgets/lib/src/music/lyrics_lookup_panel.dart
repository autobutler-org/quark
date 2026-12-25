import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/lyrics_lookup_details.dart';
import '../models/music_lyric_line.dart';
import '../theme/quark_tokens.dart';
import 'lyrics_lookup_panel/lyrics_lookup_confirm_form.dart';
import 'lyrics_lookup_panel/lyrics_lookup_preview.dart';

/// Where a person is in looking one song's lyrics up online.
enum LyricsLookupStage {
  /// The song has no lyrics, and a search is offered.
  offer,

  /// The person is checking what will be sent.
  confirm,

  /// The search is running.
  searching,

  /// Lyrics were found and are shown, not yet saved.
  found,

  /// The service has no lyrics for the song.
  notFound,

  /// The service lists the song as having no words.
  instrumental,
}

/// What a song with no lyrics shows when the household allows looking them
/// up online: an offer, then exactly what will be sent to [service] for the
/// person to check, then what was found. Nothing is sent before the person
/// confirms, and nothing is saved before they tap **Save**.
///
/// The step shown is the caller's, [stage] in and the callbacks out:
/// [onStart] from the offer (or to try again after nothing was found),
/// [onSearch] with the details the person confirmed, [onSave] to keep what
/// was found, and [onCancel] to go back to the offer. [onAdd], for a caller
/// who may change the song's lyrics, adds **Add lyrics** beside the offer for
/// typing them instead. [error] is the caller's sentence for a failed search
/// or save. When [height] is null the panel
/// fills its parent's bounded height and falls back to [defaultHeight] in an
/// unbounded parent.
///
/// Keys: `lyrics_lookup_find` and `lyrics_lookup_add` on the offer's
/// buttons, `lyrics_lookup_retry`
/// and `lyrics_lookup_close` after a search with nothing to show,
/// `lyrics_lookup_title`, `lyrics_lookup_artist`, `lyrics_lookup_album`,
/// `lyrics_lookup_send` and `lyrics_lookup_cancel` while confirming,
/// `lyrics_lookup_preview`, `lyrics_lookup_save` and `lyrics_lookup_cancel`
/// on what was found, and `lyrics_lookup_error` on [error].
///
/// ```dart
/// LyricsLookupPanel(
///   stage: lookup.stage,
///   details: lookup.details,
///   service: 'LRCLIB',
///   host: 'lrclib.net',
///   lines: lookup.lines,
///   error: lookup.error,
///   onStart: lookup.start,
///   onSearch: lookup.search,
///   onSave: lookup.canSave ? lookup.save : null,
///   onCancel: lookup.cancel,
/// );
/// ```
class LyricsLookupPanel extends StatelessWidget {
  /// Creates the panel at [stage] for the song in [details].
  const LyricsLookupPanel({
    required this.stage,
    required this.details,
    required this.service,
    required this.host,
    this.lines = const [],
    this.isSaving = false,
    this.error,
    this.onStart,
    this.onSearch,
    this.onSave,
    this.onCancel,
    this.onAdd,
    this.height,
    super.key,
  });

  /// Fallback height when [height] is null and the parent offers unbounded
  /// vertical space.
  static const double defaultHeight = 320;

  /// The step to show.
  final LyricsLookupStage stage;

  /// The song's details, as the confirm step starts with them.
  final LyricsLookupDetails details;

  /// The lyrics service's name, such as `LRCLIB`.
  final String service;

  /// The lyrics service's address, such as `lrclib.net`.
  final String host;

  /// The lyrics found, shown at [LyricsLookupStage.found].
  final List<MusicLyricLine> lines;

  /// Whether the found lyrics are being saved.
  final bool isSaving;

  /// Why the last search or save failed, written by the caller, or null.
  final String? error;

  /// Called when the person asks to find lyrics online, before anything is
  /// sent.
  final VoidCallback? onStart;

  /// Called with the details the person confirmed: the moment to send them.
  final ValueChanged<LyricsLookupDetails>? onSearch;

  /// Called when the person taps **Save** on what was found. Null leaves the
  /// lyrics to read only.
  final VoidCallback? onSave;

  /// Called when the person backs out of a step.
  final VoidCallback? onCancel;

  /// Called when the person taps **Add lyrics** on the offer, to type them
  /// instead of looking them up. Null leaves the button out.
  final VoidCallback? onAdd;

  /// Optional fixed height. When null, fills the parent's bounded height (or
  /// [defaultHeight] in an unbounded parent).
  final double? height;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final nothingFound = Wrap(
      alignment: WrapAlignment.center,
      spacing: tokens.spacingSm,
      runSpacing: tokens.spacingSm,
      children: [
        TextButton(
          key: const ValueKey('lyrics_lookup_close'),
          onPressed: onCancel,
          child: const Text('Close'),
        ),
        FilledButton.tonal(
          key: const ValueKey('lyrics_lookup_retry'),
          onPressed: onStart,
          child: const Text('Check the details'),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) => SizedBox(
        height:
            height ??
            (constraints.hasBoundedHeight
                ? constraints.maxHeight
                : defaultHeight),
        child: switch (stage) {
          LyricsLookupStage.offer => EmptyStateWidget(
            icon: QuarkIcons.lyrics,
            headline: 'No lyrics for this song yet',
            subtext: onAdd == null
                ? 'No lyrics are saved with this song. You can look for them '
                      'on $service.'
                : 'You can add lyrics yourself, or look for them on $service.',
            action: Wrap(
              alignment: WrapAlignment.center,
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              children: [
                if (onAdd != null)
                  TextButton(
                    key: const ValueKey('lyrics_lookup_add'),
                    onPressed: onAdd,
                    child: const Text('Add lyrics'),
                  ),
                FilledButton.tonal(
                  key: const ValueKey('lyrics_lookup_find'),
                  onPressed: onStart,
                  child: const Text('Find lyrics online'),
                ),
              ],
            ),
          ),
          LyricsLookupStage.confirm => LyricsLookupConfirmForm(
            details: details,
            service: service,
            host: host,
            error: error,
            onSearch: onSearch,
            onCancel: onCancel,
          ),
          LyricsLookupStage.searching => Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const QuarkLoader(),
                SizedBox(height: tokens.spacingMd),
                Text(
                  'Looking for lyrics…',
                  style: TextStyle(color: tokens.mutedForeground),
                ),
              ],
            ),
          ),
          LyricsLookupStage.found => LyricsLookupPreview(
            lines: lines,
            service: service,
            isSaving: isSaving,
            error: error,
            onSave: onSave,
            onCancel: onCancel,
          ),
          LyricsLookupStage.notFound => EmptyStateWidget(
            icon: QuarkIcons.lyrics,
            headline: 'No lyrics found',
            subtext:
                '$service has no lyrics for this song. A small change to '
                'the title or artist can help.',
            action: nothingFound,
          ),
          LyricsLookupStage.instrumental => EmptyStateWidget(
            icon: QuarkIcons.lyrics,
            headline: 'No lyrics found',
            subtext: '$service lists this song as music with no words.',
            action: nothingFound,
          ),
        },
      ),
    );
  }
}
