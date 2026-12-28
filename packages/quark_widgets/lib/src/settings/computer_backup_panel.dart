import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/backup_status_device_item.dart';
import '../models/computer_backup_folder_item.dart';
import '../models/computer_backup_question.dart';
import '../photos/backup_status_card.dart';
import '../theme/quark_tokens.dart';
import 'computer_backup_panel/computer_backup_folder_row.dart';
import 'computer_backup_panel/computer_backup_question_card.dart';
import 'settings_row.dart';

/// The settings for backing up folders from a computer (#5574): what it does,
/// the switch, and once it is on the folders, the computer's name, the
/// storage device, how the backup stands and Back up now.
///
/// Every value is the caller's, and so is every sentence about how a backup
/// went: [summary], [status], [skipped], [error], a folder's note and the [question].
/// While [question] is set the panel shows it in place of Back up now.
///
/// Key prefixes: `computer_backup_enabled` on the switch,
/// `computer_backup_folder_<id>`, `computer_backup_choose_again_<id>` and
/// `computer_backup_remove_<id>` on each folder, `computer_backup_add` on Add folder,
/// `computer_backup_shortcut_<id>` on each shortcut, `computer_backup_name`
/// and `computer_backup_device` on those rows, `computer_backup_status` on
/// the status, `computer_backup_question`, `computer_backup_accept` and
/// `computer_backup_decline` on the question, `computer_backup_now`,
/// `computer_backup_stop`, `computer_backup_show_skipped`,
/// `computer_backup_show_deleted`, `computer_backup_keep_running`,
/// `computer_backup_only_open` and `computer_backup_quit`, those of [BackupStatusCard] and
/// `computer_backup_error`.
///
/// ```dart
/// ComputerBackupPanel(
///   enabled: settings.enabled,
///   onEnabledChanged: setEnabled,
///   folders: folders,
///   onRemoveFolder: removeFolder,
///   shortcuts: const {'downloads': 'Downloads'},
///   onAddFolder: addFolder,
///   computerName: settings.computerName,
///   onRename: rename,
///   onBackUpNow: controller.run,
/// );
/// ```
class ComputerBackupPanel extends StatelessWidget {
  /// Creates the panel.
  const ComputerBackupPanel({
    required this.enabled,
    this.onEnabledChanged,
    this.keepsRunning,
    this.onKeepsRunningChanged,
    this.onQuit,
    this.folders = const [],
    this.onRemoveFolder,
    this.onChooseFolderAgain,
    this.shortcuts = const {},
    this.onAddFolder,
    this.computerName = '',
    this.onRename,
    this.deviceName,
    this.onChooseDevice,
    this.summary,
    this.onRetryAll,
    this.status = '',
    this.isBusy = false,
    this.progress,
    this.question,
    this.onAnswer,
    this.onBackUpNow,
    this.onStop,
    this.skipped = const [],
    this.onShowSkipped,
    this.onShowDeleted,
    this.error,
    super.key,
  });

  /// Whether backup is on. Off shows only the description and the switch.
  final bool enabled;

  /// Called with the new value when the switch is flipped. Null disables it.
  final ValueChanged<bool>? onEnabledChanged;

  /// Whether the app keeps running, and backing up, with its window closed
  /// (#5578). Null, where that is not offered, shows a sentence saying so in
  /// place of the switch.
  final bool? keepsRunning;

  /// Called with the new value when that switch is flipped. Null disables it.
  final ValueChanged<bool>? onKeepsRunningChanged;

  /// Called by **Quit Quark**, shown while [keepsRunning] is true. Null
  /// disables it.
  final VoidCallback? onQuit;

  /// The folders being backed up.
  final List<ComputerBackupFolderItem> folders;

  /// Called by a folder's Remove with its id. Null disables every Remove.
  final ValueChanged<String>? onRemoveFolder;

  /// Called by a folder's Choose this folder again with its id. Null disables
  /// it.
  final ValueChanged<String>? onChooseFolderAgain;

  /// Folders worth suggesting, as an id and a label such as `Downloads`.
  /// Each is a button beside Add folder.
  final Map<String, String> shortcuts;

  /// Called by Add folder with null, and by a shortcut with its id. Null
  /// disables them.
  final ValueChanged<String?>? onAddFolder;

  /// What this computer is called on the Quark.
  final String computerName;

  /// Called when the name's row is tapped. Null leaves the row inert.
  final VoidCallback? onRename;

  /// The storage device the backup goes to. Null leaves the row out, as for
  /// an account that has no choice.
  final String? deviceName;

  /// Called when the storage device's row is tapped. Null leaves it inert.
  final VoidCallback? onChooseDevice;

  /// How the backup stands (#5579), as a card above [status]. Null, and while
  /// [isBusy] or a [question] is asked, shows none.
  final BackupStatusDeviceItem? summary;

  /// Called by the [summary]'s **Retry all**.
  final VoidCallback? onRetryAll;

  /// What the backup is doing or waiting for, in a sentence or two. Empty
  /// shows nothing.
  final String status;

  /// Whether a backup is going, which offers Stop in place of Back up now.
  final bool isBusy;

  /// How far a backup is, from 0 to 1. Null while [isBusy] shows a loader
  /// instead, for a backup that is still counting.
  final double? progress;

  /// What the person has to answer before anything is copied. Null when
  /// nothing is asked.
  final ComputerBackupQuestion? question;

  /// Called with the answer to [question], true to go ahead.
  final ValueChanged<bool>? onAnswer;

  /// Called by Back up now. Null disables it, as does an empty [folders].
  final VoidCallback? onBackUpNow;

  /// Called by Stop. Null disables it.
  final VoidCallback? onStop;

  /// What else to say about the last backup, one sentence each.
  final List<String> skipped;

  /// Called by the button that lists the files that were not copied. Null
  /// leaves it out.
  final VoidCallback? onShowSkipped;

  /// Called by the button that lists the files deleted on the Quark. Null
  /// leaves it out.
  final VoidCallback? onShowDeleted;

  /// A sentence about what went wrong, such as a folder that can't be added.
  /// Null when nothing did.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final muted = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground);
    final onAddFolder = this.onAddFolder;
    final onRemoveFolder = this.onRemoveFolder;
    final onChooseFolderAgain = this.onChooseFolderAgain;
    final deviceName = this.deviceName;
    final question = this.question;
    final summary = this.summary;
    final keepsRunning = this.keepsRunning;
    final error = this.error;
    final gap = SizedBox(height: tokens.spacingSm);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Copies new and changed files from the folders you choose to your '
          'Quark, by itself while this app is open. Deleting a file here '
          "doesn't delete it there. Hidden files are left out.",
        ),
        gap,
        Text('An admin of your Quark can open these files.', style: muted),
        SettingsRow.toggle(
          key: const ValueKey('computer_backup_enabled'),
          title: const Text('Back up my folders'),
          value: enabled,
          onChanged: onEnabledChanged,
        ),
        if (error != null) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              error,
              key: const ValueKey('computer_backup_error'),
              style: TextStyle(color: tokens.error),
            ),
          ),
          gap,
        ],
        if (enabled) ...[
          if (folders.isEmpty)
            Text('No folders yet. Add the first one below.', style: muted),
          for (final folder in folders)
            ComputerBackupFolderRow(
              folder: folder,
              onRemove: onRemoveFolder == null
                  ? null
                  : () => onRemoveFolder(folder.id),
              onChooseAgain: onChooseFolderAgain == null
                  ? null
                  : () => onChooseFolderAgain(folder.id),
            ),
          gap,
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('computer_backup_add'),
                onPressed: onAddFolder == null ? null : () => onAddFolder(null),
                icon: const Icon(
                  QuarkIcons.create_new_folder_outlined,
                  size: 18,
                ),
                label: const Text('Add folder'),
              ),
              for (final MapEntry(key: id, value: label) in shortcuts.entries)
                OutlinedButton(
                  key: ValueKey('computer_backup_shortcut_$id'),
                  onPressed: onAddFolder == null ? null : () => onAddFolder(id),
                  child: Text('Add $label'),
                ),
            ],
          ),
          gap,
          const Divider(height: 1),
          SettingsRow(
            key: const ValueKey('computer_backup_name'),
            title: const Text('Name of this computer'),
            subtitle: Text(computerName),
            chevron: true,
            onTap: onRename,
          ),
          if (deviceName != null) ...[
            const Divider(height: 1),
            SettingsRow(
              key: const ValueKey('computer_backup_device'),
              title: const Text('Storage device'),
              subtitle: Text(deviceName),
              chevron: true,
              onTap: onChooseDevice,
            ),
          ],
          const Divider(height: 1),
          if (keepsRunning != null) ...[
            SettingsRow.toggle(
              key: const ValueKey('computer_backup_keep_running'),
              title: const Text('Keep backing up when Quark is closed'),
              subtitle: const Text(
                'Quark also starts by itself, without a window, when you log '
                'in to this computer.',
              ),
              value: keepsRunning,
              onChanged: onKeepsRunningChanged,
            ),
            if (keepsRunning) ...[
              Text(
                'Quark keeps running when you close its window. To see it, '
                'open Quark again. To stop it, choose Quit Quark.',
                style: muted,
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('computer_backup_quit'),
                  onPressed: onQuit,
                  child: const Text('Quit Quark'),
                ),
              ),
            ],
            const Divider(height: 1),
          ] else ...[
            gap,
            Text(
              'Closing Quark pauses backup. What changed in the meantime is '
              'copied the next time you open it.',
              key: const ValueKey('computer_backup_only_open'),
              style: muted,
            ),
          ],
          gap,
          if (summary != null && !isBusy && question == null) ...[
            BackupStatusCard(device: summary, onRetryAll: onRetryAll),
            gap,
          ],
          if (status.isNotEmpty) ...[
            Row(
              spacing: tokens.spacingSm,
              children: [
                if (isBusy && progress == null) const QuarkLoader(size: 20),
                Expanded(
                  child: Text(
                    status,
                    key: const ValueKey('computer_backup_status'),
                    style: const TextStyle(
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            gap,
          ],
          if (isBusy && progress != null) ...[
            LinearProgressIndicator(
              value: progress!.clamp(0, 1).toDouble(),
              color: tokens.primary,
              backgroundColor: tokens.border,
            ),
            gap,
          ],
          if (!isBusy)
            for (final line in skipped) Text(line, style: muted),
          if (!isBusy && onShowSkipped != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('computer_backup_show_skipped'),
                onPressed: onShowSkipped,
                child: const Text('Show files that were not copied'),
              ),
            ),
          if (!isBusy && onShowDeleted != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('computer_backup_show_deleted'),
                onPressed: onShowDeleted,
                child: const Text('Show files deleted on your Quark'),
              ),
            ),
          if (question != null)
            ComputerBackupQuestionCard(question: question, onAnswer: onAnswer)
          else
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: isBusy
                  ? OutlinedButton(
                      key: const ValueKey('computer_backup_stop'),
                      onPressed: onStop,
                      child: const Text('Stop'),
                    )
                  : FilledButton(
                      key: const ValueKey('computer_backup_now'),
                      onPressed: folders.isEmpty ? null : onBackUpNow,
                      child: const Text('Back up now'),
                    ),
            ),
        ],
      ],
    );
  }
}
