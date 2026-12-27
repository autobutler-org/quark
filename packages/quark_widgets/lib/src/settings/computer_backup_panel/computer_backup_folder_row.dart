import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/computer_backup_folder_item.dart';
import '../../theme/quark_tokens.dart';

/// One folder a `ComputerBackupPanel` lists: its name over where it is, what
/// is wrong with it if anything is, and Remove.
///
/// Key prefixes: `computer_backup_folder_<id>` on the row and
/// `computer_backup_remove_<id>` on Remove.
///
/// ```dart
/// ComputerBackupFolderRow(
///   folder: folder,
///   onRemove: () => confirmRemove(folder.id),
/// );
/// ```
class ComputerBackupFolderRow extends StatelessWidget {
  /// Creates the row for [folder].
  const ComputerBackupFolderRow({
    required this.folder,
    this.onRemove,
    super.key,
  });

  /// The folder.
  final ComputerBackupFolderItem folder;

  /// Called by Remove. Null disables it.
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final small = Theme.of(context).textTheme.bodySmall;
    final note = folder.note;

    return Padding(
      key: ValueKey('computer_backup_folder_${folder.id}'),
      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
      child: Row(
        spacing: tokens.spacingSm,
        children: [
          Icon(QuarkIcons.folder, color: tokens.mutedForeground),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  folder.name,
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
                Text(
                  folder.path,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: small?.copyWith(color: tokens.mutedForeground),
                ),
                if (note != null)
                  Text(note, style: small?.copyWith(color: tokens.error)),
              ],
            ),
          ),
          TextButton(
            key: ValueKey('computer_backup_remove_${folder.id}'),
            onPressed: onRemove,
            child: Text('Remove', semanticsLabel: 'Remove ${folder.name}'),
          ),
        ],
      ),
    );
  }
}
