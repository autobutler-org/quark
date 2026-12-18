import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/transcode_drop_item.dart';
import '../theme/quark_tokens.dart';

/// A non-blocking disclosure shown inside `TranscodeDialog` when converting a
/// video into the selected format will drop detected content such as
/// subtitles, chapters, timecode, rotation, or file details.
///
/// The copy comes in already worded for the user: [warning] states what won't
/// be kept, optional [drops] lists track details when multiple items or named
/// tracks are affected, and optional [keptSummary] confirms what survives the
/// conversion.
///
/// Key prefixes: `transcode_drop_warning` on the container,
/// `transcode_drop_item_<kind>` on each detail row when rendered, and
/// `transcode_drop_kept` on the kept summary line.
///
/// ```dart
/// TranscodeDropWarning(
///   warning: "This version won't keep the subtitles and chapters.",
///   keptSummary: 'It keeps the picture and sound as they are.',
///   drops: const [
///     TranscodeDropItem(
///       kind: 'subtitles',
///       summary: '2 subtitle tracks',
///       count: 2,
///       labels: ['English', 'Spanish'],
///     ),
///     TranscodeDropItem(kind: 'chapters', summary: '5 chapters', count: 5),
///   ],
/// )
/// ```
class TranscodeDropWarning extends StatelessWidget {
  /// Creates a warning disclosure for [warning] with optional [drops] and
  /// [keptSummary].
  const TranscodeDropWarning({
    required this.warning,
    this.drops = const [],
    this.keptSummary,
    super.key,
  });

  /// Plain-language headline naming what the converted version won't keep.
  final String warning;

  /// Optional structured details for each dropped category. Rendered as
  /// concise rows when more than one category is dropped or when any entry
  /// carries individual track labels.
  final List<TranscodeDropItem> drops;

  /// Optional plain-language note confirming what the conversion keeps.
  final String? keptSummary;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final showDetails =
        drops.length > 1 || drops.any((drop) => drop.labels.isNotEmpty);
    final kept = keptSummary;

    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('transcode_drop_warning'),
        width: double.infinity,
        padding: EdgeInsets.all(tokens.spacingSm + tokens.spacingXs),
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            tokens.warning.withValues(alpha: 0.1),
            tokens.card,
          ),
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          border: Border.all(color: tokens.warning.withValues(alpha: 0.4)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                QuarkIcons.warning_amber,
                size: 18,
                color: tokens.warning,
              ),
            ),
            SizedBox(width: tokens.spacingSm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    warning,
                    style: textTheme.bodyMedium?.copyWith(
                      color: tokens.foreground,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (showDetails) ...[
                    SizedBox(height: tokens.spacingXs),
                    for (final drop in drops)
                      Padding(
                        padding: EdgeInsets.only(top: tokens.spacingXs / 2),
                        child: Text(
                          drop.labels.isEmpty
                              ? '• ${drop.summary}'
                              : '• ${drop.summary} (${drop.labels.join(', ')})',
                          key: ValueKey('transcode_drop_item_${drop.kind}'),
                          style: textTheme.bodySmall?.copyWith(
                            color: tokens.secondaryForeground,
                          ),
                        ),
                      ),
                  ],
                  if (kept != null && kept.isNotEmpty) ...[
                    SizedBox(height: tokens.spacingXs),
                    Text(
                      kept,
                      key: const ValueKey('transcode_drop_kept'),
                      style: textTheme.bodySmall?.copyWith(
                        color: tokens.secondaryForeground,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
