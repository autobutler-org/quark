import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/classical_music_models.dart';
import '../theme/quark_tokens.dart';
import 'music_cover_art.dart';

/// One classical work row showing the work title, optional composer and catalog
/// number, and how many recordings the listener owns.
///
/// The caller owns cover art loading through [coverBuilder] and opens the work
/// page from [onTap].
///
/// Key prefix: `classical_work_<workKey>` on the row.
///
/// ```dart
/// ClassicalWorkTile(
///   item: const ClassicalWorkItem(
///     workKey: 'mb:sym5',
///     title: 'Symphony No. 5 in C minor, Op. 67',
///     composer: 'Ludwig van Beethoven',
///     recordingCount: 3,
///     trackCount: 12,
///   ),
///   onTap: openWork,
/// );
/// ```
class ClassicalWorkTile extends StatelessWidget {
  /// Creates a work row for [item].
  const ClassicalWorkTile({
    required this.item,
    required this.onTap,
    this.showComposer = true,
    this.coverBuilder,
    super.key,
  });

  /// Work metadata and recording counts.
  final ClassicalWorkItem item;

  /// Whether to include the composer name in the subtitle (false on a
  /// composer's own page).
  final bool showComposer;

  /// Builds representative cover art. Null shows the placeholder.
  final WidgetBuilder? coverBuilder;

  /// Called with [ClassicalWorkItem.workKey] when the row is tapped.
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final recCount = item.recordingCount > 0 ? item.recordingCount : 1;
    final recLabel = '$recCount ${recCount == 1 ? 'recording' : 'recordings'}';
    final subtitleParts = <String>[
      if (showComposer)
        item.composer.trim().isNotEmpty
            ? item.composer.trim()
            : 'Composer not tagged',
      if (item.catalogNo.trim().isNotEmpty &&
          !item.title.toLowerCase().contains(
            item.catalogNo.trim().toLowerCase(),
          ))
        item.catalogNo.trim(),
      recLabel,
    ];

    return ListTile(
      key: ValueKey('classical_work_${item.workKey}'),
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
            semanticLabel: 'Cover for ${item.title}',
            coverBuilder: coverBuilder,
          ),
        ),
      ),
      title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        subtitleParts.join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: tokens.mutedForeground,
        ),
      ),
      trailing: Icon(QuarkIcons.chevron_right, color: tokens.mutedForeground),
      onTap: () => onTap(item.workKey),
    );
  }
}
