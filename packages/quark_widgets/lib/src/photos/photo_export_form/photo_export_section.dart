import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One labeled part of [PhotoExportForm]: [title] over [child], with [note]
/// under it in the secondary color when set.
class PhotoExportSection extends StatelessWidget {
  /// Creates a section titled [title].
  const PhotoExportSection({
    required this.title,
    required this.child,
    this.note,
    super.key,
  });

  /// The section's name, such as "Size".
  final String title;

  /// The section's controls.
  final Widget child;

  /// A line explaining the section, or null for none.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final note = this.note;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Text(title, style: textTheme.titleSmall),
        child,
        if (note != null)
          Text(
            note,
            style: textTheme.bodySmall?.copyWith(
              color: tokens.secondaryForeground,
            ),
          ),
      ],
    );
  }
}
