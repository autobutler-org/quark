import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/computer_backup_folder_item.dart';
import '../../theme/quark_tokens.dart';

/// One folder a `ComputerBackupPanel` lists: its name over where it is, what
/// is wrong with it if anything is, **Choose this folder again** when that
/// helps, and Remove.
///
/// Key prefixes: `computer_backup_folder_<id>` on the row,
/// `computer_backup_choose_again_<id>` on Choose this folder again and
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
    this.onChooseAgain,
    super.key,
  });

  /// The folder.
  final ComputerBackupFolderItem folder;

  /// Called by Remove. Null disables it.
  final VoidCallback? onRemove;

  /// Called by Choose this folder again, shown while
  /// [ComputerBackupFolderItem.canChooseAgain] is true. Null disables it.
  final VoidCallback? onChooseAgain;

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
                if (folder.canChooseAgain)
                  TextButton(
                    key: ValueKey('computer_backup_choose_again_${folder.id}'),
                    onPressed: onChooseAgain,
                    child: Text(
                      'Choose this folder again',
                      semanticsLabel: 'Choose ${folder.name} again',
                    ),
                  ),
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
