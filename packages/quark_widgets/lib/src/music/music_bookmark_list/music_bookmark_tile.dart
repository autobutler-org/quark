import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// One row of `MusicBookmarkList`: the marked time, the note, and a delete
/// button.
class MusicBookmarkTile extends StatelessWidget {
  /// Creates a row for a bookmark at [time] with [note].
  const MusicBookmarkTile({
    required this.time,
    required this.note,
    required this.onTap,
    required this.onDelete,
    this.deleteKey,
    super.key,
  });

  /// Where the bookmark is, as the player writes a time ("1:05:30").
  final String time;

  /// What the listener wrote; empty when nothing.
  final String note;

  /// Called when the row is tapped.
  final VoidCallback onTap;

  /// Called when the delete button is pressed. Null disables it.
  final VoidCallback? onDelete;

  /// The delete button's key.
  final Key? deleteKey;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ListTile(
      dense: true,
      leading: SizedBox(
        width: 72,
        child: Text(
          time,
          style: TextStyle(
            color: tokens.mutedForeground,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
      title: Text(
        note.isEmpty ? 'Bookmark' : note,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: note.isEmpty ? TextStyle(color: tokens.mutedForeground) : null,
      ),
      trailing: IconButton(
        key: deleteKey,
        tooltip: 'Delete bookmark',
        icon: const Icon(QuarkIcons.delete_outline),
        onPressed: onDelete,
      ),
      onTap: onTap,
    );
  }
}
