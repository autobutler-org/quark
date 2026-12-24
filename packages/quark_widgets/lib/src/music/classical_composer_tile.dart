import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/classical_music_models.dart';
import '../theme/quark_tokens.dart';
import 'music_cover_art.dart';

/// One composer row with representative cover art and plain library counts.
///
/// The caller owns image loading through [coverBuilder] and handles navigation
/// through [onTap].
///
/// Key prefix: `classical_composer_<name>` on the row.
///
/// ```dart
/// ClassicalComposerTile(
///   item: const ClassicalComposerItem(
///     name: 'Ludwig van Beethoven',
///     workCount: 9,
///     trackCount: 36,
///   ),
///   onTap: openComposer,
/// );
/// ```
class ClassicalComposerTile extends StatelessWidget {
  /// Creates a composer row for [item].
  const ClassicalComposerTile({
    required this.item,
    required this.onTap,
    this.coverBuilder,
    super.key,
  });

  /// Composer metadata and counts.
  final ClassicalComposerItem item;

  /// Builds representative cover art. Null shows the placeholder.
  final WidgetBuilder? coverBuilder;

  /// Called with [ClassicalComposerItem.name] when the row is tapped.
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final workText =
        '${item.workCount} ${item.workCount == 1 ? 'work' : 'works'}';
    final trackText =
        '${item.trackCount} ${item.trackCount == 1 ? 'track' : 'tracks'}';
    final subtitle = item.workCount > 0 ? '$workText · $trackText' : trackText;

    return ListTile(
      key: ValueKey('classical_composer_${item.name}'),
      contentPadding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
      minTileHeight: kMinInteractiveDimension,
      minVerticalPadding: tokens.spacingSm,
      horizontalTitleGap: tokens.spacingSm,
      titleTextStyle: theme.textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w500,
      ),
      leading: ClipOval(
        child: SizedBox.square(
          dimension: 40,
          child: MusicCoverArt(
            semanticLabel: 'Cover for ${item.name}',
            coverBuilder: coverBuilder,
          ),
        ),
      ),
      title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: tokens.mutedForeground,
        ),
      ),
      trailing: Icon(QuarkIcons.chevron_right, color: tokens.mutedForeground),
      onTap: () => onTap(item.name),
    );
  }
}
