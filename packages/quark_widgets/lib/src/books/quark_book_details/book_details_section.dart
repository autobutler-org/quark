import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One titled group of fields in `QuarkBookDetails`, such as "Publication".
/// With no [children] it draws nothing, so a book with none of a section's
/// fields has no empty heading.
class BookDetailsSection extends StatelessWidget {
  /// A section called [title] around [children].
  const BookDetailsSection({
    required this.title,
    required this.children,
    super.key,
  });

  /// The section's heading.
  final String title;

  /// Its fields.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(top: tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          ...children,
        ],
      ),
    );
  }
}
