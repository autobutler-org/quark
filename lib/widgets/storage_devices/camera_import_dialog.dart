import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/models/camera_card_offer.dart';
import 'package:quark/widgets/notifications/notification_copy.dart';

/// A drive a camera import can go to: its serial, empty for built-in
/// storage, and its name.
typedef CameraImportDrive = ({String serial, String name});

/// What [CameraImportDialog] pops when the person confirms: the drive and
/// folder to import into, and whether to eject the card afterwards.
typedef CameraImportChoice = ({String serial, String path, bool eject});

/// Asks where a camera card's photos go before importing them (#4186): says
/// what [offer] holds, offers the folder the last import used (on one of
/// [drives], which is never the card), a way to choose another through
/// [pickFolder], and whether to eject the card when done. It pops a
/// [CameraImportChoice], or null when dismissed.
///
/// Keys: `camera_import_drive` on the drive menu (shown when there is more
/// than one drive), `camera_import_change_folder`, `camera_import_eject` and
/// `camera_import_start`.
class CameraImportDialog extends StatefulWidget {
  /// Creates the dialog for the card named [cardName].
  const CameraImportDialog({
    required this.cardName,
    required this.offer,
    required this.drives,
    required this.pickFolder,
    super.key,
  });

  /// The card's name, for the title.
  final String cardName;

  /// What the card holds and where the last import went.
  final CameraCardOffer offer;

  /// The drives the photos can go to. One whose serial is the offer's
  /// destination is chosen first; otherwise the first.
  final List<CameraImportDrive> drives;

  /// Asks for a folder on a drive, by serial and name, answering it with a
  /// leading `/`, or null when dismissed.
  final Future<String?> Function(String serial, String driveName) pickFolder;

  @override
  State<CameraImportDialog> createState() => _CameraImportDialogState();
}

class _CameraImportDialogState extends State<CameraImportDialog> {
  late CameraImportDrive? _drive = _initialDrive();
  late String _path = widget.offer.destinationPath;
  var _eject = false;

  CameraImportDrive? _initialDrive() {
    final drives = widget.drives;
    for (final drive in drives) {
      if (drive.serial == widget.offer.destinationSerial) return drive;
    }
    return drives.isEmpty ? null : drives.first;
  }

  Future<void> _changeFolder() async {
    final drive = _drive;
    if (drive == null) return;
    final picked = await widget.pickFolder(drive.serial, drive.name);
    if (picked == null || !mounted) return;
    setState(
      () =>
          _path = picked.split('/').where((part) => part.isNotEmpty).join('/'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final offer = widget.offer;
    final drive = _drive;
    final folder = _path.isEmpty ? '/' : _path;
    final now = DateTime.now();
    final year = now.year.toString();
    final day =
        '$year-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    return AlertDialog(
      title: Text('Import from ${widget.cardName}'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'This card holds '
                '${cameraCardContents(photos: offer.photos, videos: offer.videos)}. '
                '${offer.imported ? 'They were all imported before, so only new ones are copied.' : 'Any already on your Quark are skipped.'}',
              ),
              const SizedBox(height: 16),
              Text('Save to', style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              if (widget.drives.length > 1)
                DropdownButton<CameraImportDrive>(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
                  key: const ValueKey('camera_import_drive'),
                  value: drive,
                  isExpanded: true,
                  items: [
                    for (final d in widget.drives)
                      DropdownMenuItem(value: d, child: Text(d.name)),
                  ],
                  onChanged: (d) => setState(() => _drive = d),
                ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.drives.length > 1 || drive == null
                          ? folder
                          : '${drive.name}: $folder',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const ValueKey('camera_import_change_folder'),
                    onPressed: drive == null
                        ? null
                        : () => unawaited(_changeFolder()),
                    child: const Text('Change folder'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Photos go into a folder for each day they were taken, '
                'such as $folder/$year/$day. The card is not changed.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                key: const ValueKey('camera_import_eject'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _eject,
                onChanged: (value) => setState(() => _eject = value ?? false),
                title: const Text('Eject the card when done'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('camera_import_start'),
          onPressed: drive == null
              ? null
              : () => Navigator.of(
                  context,
                ).pop((serial: drive.serial, path: _path, eject: _eject)),
          child: const Text('Import'),
        ),
      ],
    );
  }
}
