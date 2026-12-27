import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// A quiet section header grouping the movements of one classical work inside
/// an album track list.
///
/// Key prefixes: `classical_work_header_<workKey>` on the container,
/// `classical_work_header_open_<workKey>` on the work title button when
/// [onOpenWork] is provided, and `classical_work_header_play_<workKey>` on
/// **Play work**.
///
/// ```dart
/// ClassicalWorkGroupHeader(
///   workKey: 'mb:sym5',
///   title: 'Symphony No. 5 in C minor, Op. 67',
///   composer: 'Ludwig van Beethoven',
///   onPlayWork: playWork,
///   onOpenWork: openWork,
/// );
/// ```
class ClassicalWorkGroupHeader extends StatelessWidget {
  /// Creates a work group header for [workKey].
  const ClassicalWorkGroupHeader({
    required this.workKey,
    required this.title,
    required this.onPlayWork,
    this.composer = '',
    this.onOpenWork,
    super.key,
  });

  /// Stable canonical work key.
  final String workKey;

  /// Work title displayed in the header.
  final String title;

  /// Optional composer shown beneath the title.
  final String composer;

  /// Called when **Play work** is tapped.
  final VoidCallback onPlayWork;

  /// Optional callback to open the full work comparison page.
  final VoidCallback? onOpenWork;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return DecoratedBox(
      key: ValueKey('classical_work_header_$workKey'),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(
          top: BorderSide(color: tokens.border),
          bottom: BorderSide(color: tokens.border),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: onOpenWork != null
                    ? ValueKey('classical_work_header_open_$workKey')
                    : null,
                onTap: onOpenWork,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.cardForeground,
                        ),
                      ),
                      if (composer.trim().isNotEmpty) ...[
                        SizedBox(height: tokens.spacingXs / 2),
                        Text(
                          composer.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: tokens.mutedForeground,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            SizedBox(width: tokens.spacingSm),
            TextButton.icon(
              key: ValueKey('classical_work_header_play_$workKey'),
              style: TextButton.styleFrom(
                minimumSize: const Size(
                  kMinInteractiveDimension,
                  kMinInteractiveDimension,
                ),
              ),
              icon: const Icon(QuarkIcons.play_arrow),
              label: const Text('Play work'),
              onPressed: onPlayWork,
            ),
          ],
        ),
      ),
    );
  }
}
