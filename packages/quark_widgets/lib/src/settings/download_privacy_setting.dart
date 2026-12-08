import 'package:material_ui/material_ui.dart';

import '../layout/quark_section.dart';
import 'settings_row.dart';

/// The Settings section that decides what a photo loses when it is
/// downloaded: **Remove location from photos I download**, the GPS tags,
/// and **Also remove camera details**, the make, model, lens and serial
/// numbers. Each switch says what it means and which files it reaches.
///
/// Both values are the caller's, [removeLocation] and [removeCamera] in and
/// [onRemoveLocationChanged] and [onRemoveCameraChanged] out. A null callback
/// disables its switch.
///
/// Keys: `settings_download_remove_location` and
/// `settings_download_remove_camera` on the switch rows.
///
/// ```dart
/// DownloadPrivacySetting(
///   removeLocation: settings.removeDownloadLocation.value,
///   removeCamera: settings.removeDownloadCamera.value,
///   onRemoveLocationChanged: setRemoveLocation,
///   onRemoveCameraChanged: setRemoveCamera,
/// )
/// ```
class DownloadPrivacySetting extends StatelessWidget {
  /// Creates the section showing [removeLocation] and [removeCamera].
  const DownloadPrivacySetting({
    required this.removeLocation,
    required this.removeCamera,
    this.onRemoveLocationChanged,
    this.onRemoveCameraChanged,
    super.key,
  });

  /// Whether a downloaded photo loses where it was taken.
  final bool removeLocation;

  /// Whether a downloaded photo loses the camera it was taken with.
  final bool removeCamera;

  /// Called with the new value when the location switch is flipped. Null
  /// disables it.
  final ValueChanged<bool>? onRemoveLocationChanged;

  /// Called with the new value when the camera switch is flipped. Null
  /// disables it.
  final ValueChanged<bool>? onRemoveCameraChanged;

  @override
  Widget build(BuildContext context) {
    return QuarkSection(
      title: 'Photo details in downloads',
      child: Column(
        children: [
          SettingsRow.toggle(
            key: const ValueKey('settings_download_remove_location'),
            title: const Text('Remove location from photos I download'),
            subtitle: const Text(
              'Copies you download or share leave out where the photo was '
              'taken. Your photos on the Quark keep it. JPEG, PNG and WebP '
              'only: HEIC, RAW and videos download unchanged.',
            ),
            value: removeLocation,
            onChanged: onRemoveLocationChanged,
            flush: true,
          ),
          SettingsRow.toggle(
            key: const ValueKey('settings_download_remove_camera'),
            title: const Text('Also remove camera details'),
            subtitle: const Text(
              'Leaves out the camera and lens make, model and serial '
              'numbers too.',
            ),
            value: removeCamera,
            onChanged: onRemoveCameraChanged,
            flush: true,
          ),
        ],
      ),
    );
  }
}
