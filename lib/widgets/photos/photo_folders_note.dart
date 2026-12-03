import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One line at the top of Photos saying the account's photo folders setting
/// keeps some folders out (#4172), so a picture that is in Files but not here
/// is explained, with a button to the setting.
///
/// The caller decides when it shows and where the button goes.
///
/// Keys: `photo_folders_note` on the line, `photo_folders_note_settings` on
/// its button.
///
/// ```dart
/// if (c.isFolderFiltered)
///   PhotoFoldersNote(onOpenSettings: () => context.go(settingsRoute))
/// ```
class PhotoFoldersNote extends StatelessWidget {
  /// Creates the note.
  const PhotoFoldersNote({required this.onOpenSettings, super.key});

  /// Opens the setting that chooses the folders.
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      key: const ValueKey('photo_folders_note'),
      padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
      child: Row(
        children: [
          Flexible(
            child: Text(
              'Some folders are not shown in Photos.',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
            ),
          ),
          TextButton(
            key: const ValueKey('photo_folders_note_settings'),
            onPressed: onOpenSettings,
            child: const Text('Change'),
          ),
        ],
      ),
    );
  }
}
