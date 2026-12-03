import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The month a `PhotoTimelineScrubber`'s thumb is on, in a small card beside
/// the thumb, shown only while the thumb is being dragged.
///
/// Key: `photo_timeline_scrubber_label`, set by the scrubber.
///
/// ```dart
/// PhotoTimelineScrubberLabel(text: 'March 2025');
/// ```
class PhotoTimelineScrubberLabel extends StatelessWidget {
  /// Creates a label reading [text].
  const PhotoTimelineScrubberLabel({required this.text, super.key});

  /// The month under the thumb, such as "March 2025".
  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    // The scrubber's semantics already announce the month.
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.card,
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          border: Border.all(color: tokens.border),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingSm + tokens.spacingXs,
            vertical: tokens.spacingSm,
          ),
          child: Text(
            text,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: tokens.cardForeground,
            ),
          ),
        ),
      ),
    );
  }
}
