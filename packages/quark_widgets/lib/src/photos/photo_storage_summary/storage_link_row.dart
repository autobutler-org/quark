import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// A line in a `PhotoStorageSummary` that points somewhere space can be
/// won back, such as the trash or the duplicates review: what it is, a
/// sentence about it, and a button that goes there.
///
/// The button's key is the one the summary passes as [buttonKey].
///
/// ```dart
/// StorageLinkRow(
///   icon: QuarkIcons.delete_outline,
///   title: '2.1 GB in the trash',
///   detail: 'Space comes back once the trash is emptied.',
///   actionLabel: 'Open trash',
///   buttonKey: const ValueKey('photo_storage_trash'),
///   onPressed: openTrash,
/// );
/// ```
class StorageLinkRow extends StatelessWidget {
  /// Creates the row.
  const StorageLinkRow({
    required this.icon,
    required this.title,
    required this.detail,
    required this.actionLabel,
    required this.buttonKey,
    required this.onPressed,
    super.key,
  });

  /// The icon before the text.
  final IconData icon;

  /// The headline.
  final String title;

  /// A sentence under the headline.
  final String detail;

  /// The button's label.
  final String actionLabel;

  /// The button's key.
  final Key buttonKey;

  /// Called when the button is tapped.
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Row(
      children: [
        Icon(icon, size: 20, color: tokens.mutedForeground),
        SizedBox(width: tokens.spacingSm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: tokens.foreground,
                ),
              ),
              Text(
                detail,
                style: TextStyle(fontSize: 12, color: tokens.mutedForeground),
              ),
            ],
          ),
        ),
        SizedBox(width: tokens.spacingSm),
        OutlinedButton(
          key: buttonKey,
          onPressed: onPressed,
          child: Text(actionLabel),
        ),
      ],
    );
  }
}
