import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// A short, plain statement of what a photo collection is, at the top of the
/// view that lists it: for the archive, that archived photos leave the
/// library and search but stay in their albums; for the private collection,
/// that private photos leave everything until the password is entered
/// (#4487). Both say that nothing is deleted and that only the reader's own
/// view changes.
///
/// The caller writes the [message] and picks the [icon]; the notice only
/// lays them out in a bordered card that wraps on a narrow phone.
///
/// Key prefixes: none of its own. The caller's `key` sits on the card.
///
/// ```dart
/// PhotoCollectionNotice(
///   key: const ValueKey('photo_collection_notice'),
///   icon: QuarkIcons.archive_outlined,
///   message: 'Archived photos leave your library and search. ...',
/// );
/// ```
class PhotoCollectionNotice extends StatelessWidget {
  /// Creates the notice reading [message].
  const PhotoCollectionNotice({
    required this.icon,
    required this.message,
    super.key,
  });

  /// The glyph in front of the text: the collection's own icon.
  final IconData icon;

  /// What the collection is, in a sentence or three.
  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Container(
      margin: EdgeInsets.all(tokens.spacingMd),
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: tokens.secondaryForeground),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
