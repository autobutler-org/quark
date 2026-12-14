import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The heading over one section of a `CleanupReviewList`: its title and how
/// many it holds, and, when the list shows fewer than [total], how many of
/// them are shown.
///
/// Key prefix: `cleanup_section_<name>` on the heading.
///
/// ```dart
/// CleanupSectionHeading(
///   name: 'screenshots',
///   title: 'Screenshots',
///   shown: 200,
///   total: 1240,
/// );
/// ```
class CleanupSectionHeading extends StatelessWidget {
  /// Creates the heading.
  const CleanupSectionHeading({
    required this.name,
    required this.title,
    required this.shown,
    required this.total,
    this.note,
    super.key,
  });

  /// The section's name, the suffix of its key.
  final String name;

  /// What the section is called.
  final String title;

  /// How many the list shows.
  final int shown;

  /// How many there are, shown or not.
  final int total;

  /// A line under the title saying how the section was chosen, or null.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final note = this.note;
    return Padding(
      key: ValueKey('cleanup_section_$name'),
      padding: EdgeInsets.only(top: tokens.spacingSm, bottom: tokens.spacingSm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$title · $total',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: tokens.foreground,
            ),
          ),
          if (note != null)
            Text(
              note,
              style: TextStyle(fontSize: 12, color: tokens.mutedForeground),
            ),
          if (shown < total)
            Text(
              'Showing the first $shown. Delete some to see the rest.',
              style: TextStyle(fontSize: 12, color: tokens.mutedForeground),
            ),
        ],
      ),
    );
  }
}
