import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../layout/quark_section.dart';
import '../../theme/quark_tokens.dart';
import '../google_drive_import_models.dart';
import 'google_drive_byte_format.dart';

/// Destination drive picker listing the internal drive (default) and any
/// attached USB drives with their available free space.
class GoogleDriveDestinationSection extends StatelessWidget {
  /// Creates the destination drive selector section.
  const GoogleDriveDestinationSection({
    required this.drives,
    required this.selectedSerial,
    required this.enabled,
    required this.onSelectDrive,
    super.key,
  });

  /// Writable destination drives reported by the Quark.
  final List<GoogleDriveDestinationDrive> drives;

  /// Currently selected drive serial (`''` for internal drive).
  final String selectedSerial;

  /// Whether the selection can be changed right now.
  final bool enabled;

  /// Called with the chosen drive's serial when tapped.
  final ValueChanged<String> onSelectDrive;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;

    return QuarkSection(
      key: const ValueKey('gdrive_destination_section'),
      title: 'Destination drive',
      child: drives.isEmpty
          ? Text(
              'No writable drives are available on this Quark.',
              style: textTheme.bodyMedium?.copyWith(
                color: tokens.secondaryForeground,
              ),
            )
          : RadioGroup<String>(
              groupValue: selectedSerial,
              onChanged: (value) {
                if (enabled && value != null) {
                  onSelectDrive(value);
                }
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final drive in drives)
                    RadioListTile<String>(
                      key: ValueKey(
                        'gdrive_drive_${drive.serial.isEmpty ? 'internal' : drive.serial}',
                      ),
                      value: drive.serial,
                      enabled: enabled,
                      contentPadding: EdgeInsets.zero,
                      minTileHeight: kMinInteractiveDimension,
                      secondary: Icon(
                        drive.isInternal
                            ? QuarkIcons.storage
                            : QuarkIcons.usb_outlined,
                        color: tokens.secondaryForeground,
                      ),
                      title: Text(
                        drive.name,
                        style: textTheme.bodyMedium?.copyWith(
                          color: tokens.foreground,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      subtitle: Text(
                        '${formatGoogleDriveBytes(drive.freeBytes)} available',
                        style: textTheme.bodySmall?.copyWith(
                          color: tokens.secondaryForeground,
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}
