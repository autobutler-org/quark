import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// How long a photo that arrived on its own, by a phone backing up or a
/// Google Photos import, stays in a To-Do collection: a row of chips from
/// one week to three months, or until the person takes it out.
///
/// Holds nothing. [days] is the window as it stands: a number of days, `0`
/// for "Until I remove them", or null for no window at all, which only shows
/// as a choice ("Not used") when [allowOff] is set, as in a collection's
/// rules where the window is one rule among many. Every pick goes out
/// through [onChanged]. A window the chips do not offer, set some other way,
/// shows as one more chip so it is never silently lost.
///
/// Key prefixes: `review_window_<days>` on each chip (`review_window_7`,
/// `review_window_0` for "Until I remove them") and `review_window_off` on
/// "Not used".
///
/// ```dart
/// ReviewWindowPicker(
///   days: rules.reviewDays,
///   onChanged: (days) => setState(() => rules = rules.withReviewDays(days)),
/// );
/// ```
class ReviewWindowPicker extends StatelessWidget {
  /// Creates the picker over [days].
  const ReviewWindowPicker({
    required this.days,
    required this.onChanged,
    this.allowOff = false,
    super.key,
  });

  /// The windows offered, in days, shortest first; `0` keeps photos until
  /// the person takes them out.
  static const choices = [7, 14, 30, 60, 90, 0];

  /// The window chosen: days, `0` for no limit, or null for none.
  final int? days;

  /// Called with the window picked: days, `0` for no limit, or null for
  /// "Not used".
  final ValueChanged<int?> onChanged;

  /// Whether "Not used" is a choice, turning the window off.
  final bool allowOff;

  /// What the chip for [days] reads: "1 week", "1 month", "Until I remove
  /// them", or "45 days" for a window the chips do not offer.
  static String labelFor(int days) => switch (days) {
    0 => 'Until I remove them',
    7 => '1 week',
    14 => '2 weeks',
    30 => '1 month',
    60 => '2 months',
    90 => '3 months',
    1 => '1 day',
    _ => '$days days',
  };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final days = this.days;
    final offered = [
      ...choices,
      if (days != null && !choices.contains(days)) days,
    ];
    return Wrap(
      spacing: tokens.spacingXs,
      runSpacing: tokens.spacingXs,
      children: [
        if (allowOff)
          ChoiceChip(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: const ValueKey('review_window_off'),
            label: const Text('Not used'),
            selected: days == null,
            onSelected: (_) => onChanged(null),
          ),
        for (final choice in offered)
          ChoiceChip(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: ValueKey('review_window_$choice'),
            label: Text(labelFor(choice)),
            selected: days == choice,
            onSelected: (_) => onChanged(choice),
          ),
      ],
    );
  }
}
