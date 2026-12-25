import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/classical_music_models.dart';
import '../theme/quark_tokens.dart';
import 'music_cover_art.dart';

/// One recording a musician took part in, on that musician's page: the work
/// played, the part they played in it (`Conductor`, `Piano`), and the
/// composer, year and album it comes from.
///
/// The caller owns cover art loading through [coverBuilder] and decides where
/// a tap leads from [onTap], usually the work's page.
///
/// Key prefix: `classical_person_recording_<role>_<recordingKey>` on the row.
///
/// ```dart
/// ClassicalPersonRecordingTile(
///   item: const ClassicalPersonRecordingItem(
///     recordingKey: 'rec-mahler5',
///     role: 'conductor',
///     workKey: 'mb:mahler5',
///     workTitle: 'Symphony No. 5',
///     composer: 'Gustav Mahler',
///     year: 1987,
///   ),
///   onTap: openRecording,
/// );
/// ```
class ClassicalPersonRecordingTile extends StatelessWidget {
  /// Creates a row for [item].
  const ClassicalPersonRecordingTile({
    required this.item,
    required this.onTap,
    this.coverBuilder,
    super.key,
  });

  /// The recording and the musician's part in it.
  final ClassicalPersonRecordingItem item;

  /// Builds cover art for the recording. Null shows the placeholder.
  final WidgetBuilder? coverBuilder;

  /// Called with [item] when the row is tapped.
  final ValueChanged<ClassicalPersonRecordingItem> onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final title = item.workTitle.trim().isNotEmpty
        ? item.workTitle.trim()
        : 'Recording';
    final album = item.albumTitle.trim();
    final subtitleParts = <String>[
      item.roleLabel,
      if (item.composer.trim().isNotEmpty) item.composer.trim(),
      if (item.year > 0) '${item.year}',
      if (album.isNotEmpty && album != title) 'From "$album"',
    ];

    return ListTile(
      key: ValueKey(
        'classical_person_recording_${item.role}_${item.recordingKey}',
      ),
      contentPadding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
      minTileHeight: kMinInteractiveDimension,
      minVerticalPadding: tokens.spacingSm,
      horizontalTitleGap: tokens.spacingSm,
      titleTextStyle: theme.textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w500,
      ),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        child: SizedBox.square(
          dimension: 44,
          child: MusicCoverArt(
            semanticLabel: 'Cover for $title',
            coverBuilder: coverBuilder,
          ),
        ),
      ),
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        subtitleParts.join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: tokens.mutedForeground,
        ),
      ),
      trailing: Icon(QuarkIcons.chevron_right, color: tokens.mutedForeground),
      onTap: () => onTap(item),
    );
  }
}
