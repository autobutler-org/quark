import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_folders_controller.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/widgets/photos/export/export_folder_dialog.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Asks which folder on the drive [serial] to add, given the drive's
/// [driveName], and answers it as the folder picker does (`/` for the top),
/// or null when dismissed. A test passes its own.
typedef PhotoFolderPicker =
    Future<String?> Function(String serial, String driveName);

/// The Settings section choosing which folders feed Photos (#4172): whether
/// Photos shows everything except the listed folders or only them, the
/// folders, each with its drive and a Remove button, and a button that adds
/// one through the folder picker.
///
/// App-coupled: it reads and drives [PhotoFoldersController], opens
/// [ExportFolderDialog], and reads [AppSettings] for where that picker starts
/// on the internal drive. Shown while signed in, since the setting belongs to
/// the account.
///
/// Keys: `settings_photo_folders_mode` on the mode dropdown,
/// `settings_photo_folders_drive` on the drive dropdown (shown with more than
/// one drive), `settings_photo_folders_add` on the add button,
/// `settings_photo_folder_<index>` on each folder's row and
/// `settings_photo_folder_remove_<index>` on its button.
///
/// ```dart
/// if (signedIn) const PhotoFoldersSetting()
/// ```
class PhotoFoldersSetting extends StatefulWidget {
  /// Creates the section. A test passes its own [controller] and
  /// [pickFolder].
  const PhotoFoldersSetting({this.controller, this.pickFolder, super.key});

  /// The setting; a new [PhotoFoldersController] when null.
  final PhotoFoldersController? controller;

  /// Asks which folder to add; null opens [ExportFolderDialog].
  final PhotoFolderPicker? pickFolder;

  @override
  State<PhotoFoldersSetting> createState() => PhotoFoldersSettingState();
}

/// The state of [PhotoFoldersSetting]: the controller it made, if it made
/// one.
class PhotoFoldersSettingState extends State<PhotoFoldersSetting> {
  late final PhotoFoldersController _controller =
      widget.controller ?? PhotoFoldersController();

  static const _modeLabels = {
    PhotoFolderMode.exclude: 'Everything except these folders',
    PhotoFolderMode.include: 'Only these folders',
  };

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Future<String?> _pick(String serial, String driveName) {
    final pick = widget.pickFolder;
    if (pick != null) return pick(serial, driveName);
    final settings = AppSettings.instance;
    return ExportFolderDialog.show(
      context,
      driveName: driveName,
      rootPath: serial.isEmpty
          ? landingPath(
              isAdmin: settings.isAdmin.value,
              username: settings.username,
            )
          : '',
      listFiles: (path) => _controller.listFolder(path, serial),
      selectLabel: 'Choose this folder',
    );
  }

  Future<void> _add() async {
    final serial = _controller.addSerial;
    final folder = await _pick(serial, _controller.driveName(serial));
    if (folder == null) return;
    await _controller.addFolder(serial, folder);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return QuarkSection(
      title: 'Folders in Photos',
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final c = _controller;
          if (c.isLoading) return const Center(child: QuarkLoader(size: 20));
          final folders = c.folders;
          final drives = c.drives;
          final error = c.error;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              KeyedSubtree(
                key: ValueKey(folders.mode),
                child: QuarkDropdownField<PhotoFolderMode>(
                  key: const ValueKey('settings_photo_folders_mode'),
                  labelText: 'Photos shows',
                  initialValue: folders.mode,
                  items: [
                    for (final mode in PhotoFolderMode.values)
                      DropdownMenuItem(
                        value: mode,
                        child: Text(_modeLabels[mode]!),
                      ),
                  ],
                  onChanged: c.isSaving
                      ? null
                      : (mode) {
                          if (mode != null) unawaited(c.setMode(mode));
                        },
                ),
              ),
              SizedBox(height: tokens.spacingSm),
              if (folders.folders.isEmpty)
                Text(
                  folders.mode == PhotoFolderMode.include
                      ? 'Add the folders Photos should show. Until you add '
                            'one, every folder shows.'
                      : 'Every folder shows in Photos. Add a folder to keep '
                            'its pictures out of Photos; they stay in Files.',
                )
              else
                for (final (index, rule) in folders.folders.indexed) ...[
                  if (index > 0) const Divider(height: 1),
                  ListTile(
                    key: ValueKey('settings_photo_folder_$index'),
                    contentPadding: EdgeInsets.zero,
                    minTileHeight: kMinInteractiveDimension,
                    minVerticalPadding: tokens.spacingSm,
                    horizontalTitleGap: tokens.spacingSm,
                    title: Text(
                      rule.path.isEmpty ? 'The whole drive' : rule.path,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    subtitle: Text(
                      c.driveName(rule.serial),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.mutedForeground,
                      ),
                    ),
                    trailing: TextButton(
                      key: ValueKey('settings_photo_folder_remove_$index'),
                      onPressed: c.isSaving
                          ? null
                          : () => unawaited(c.removeFolder(rule)),
                      child: const Text('Remove'),
                    ),
                  ),
                ],
              if (drives.length > 1) ...[
                SizedBox(height: tokens.spacingSm),
                QuarkDropdownField<String>(
                  key: const ValueKey('settings_photo_folders_drive'),
                  labelText: 'Drive',
                  initialValue: c.addSerial,
                  items: [
                    for (final drive in drives)
                      DropdownMenuItem(
                        value: drive.serial,
                        child: Text(c.driveName(drive.serial)),
                      ),
                  ],
                  onChanged: (serial) {
                    if (serial != null) c.selectAddDrive(serial);
                  },
                ),
              ],
              SizedBox(height: tokens.spacingSm),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  key: const ValueKey('settings_photo_folders_add'),
                  onPressed: c.isSaving ? null : () => unawaited(_add()),
                  icon: const Icon(QuarkIcons.add),
                  label: const Text('Add folder'),
                ),
              ),
              if (error != null) ...[
                SizedBox(height: tokens.spacingSm),
                Text(error, style: TextStyle(color: tokens.error)),
              ],
            ],
          );
        },
      ),
    );
  }
}
