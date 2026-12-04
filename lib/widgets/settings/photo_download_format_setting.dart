import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_download_format.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings control choosing what downloading a HEIC photo saves (#4188):
/// **Original**, the file as stored, or **Most compatible (JPEG)**, a copy a
/// PC, an older phone or a web form can open. Each option carries a short
/// note saying what it means. The choice follows the account.
///
/// The caller owns the value; this renders it and reports the pick.
///
/// Keys: `settings_photo_download_<format>` on each option, `original` or
/// `compatible`.
///
/// ```dart
/// PhotoDownloadFormatSetting(
///   value: settings.photoDownloadFormat.value,
///   onChanged: SettingsService.setMyPhotoDownloadFormat,
/// )
/// ```
class PhotoDownloadFormatSetting extends StatelessWidget {
  /// Creates the control showing [value].
  const PhotoDownloadFormatSetting({
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// What a HEIC photo downloads as now.
  final PhotoDownloadFormat value;

  /// Called with the format the user picked.
  final ValueChanged<PhotoDownloadFormat> onChanged;

  @override
  Widget build(BuildContext context) {
    return QuarkSection(
      title: 'Photo downloads',
      child: RadioGroup<PhotoDownloadFormat>(
        groupValue: value,
        onChanged: (format) {
          if (format != null) onChanged(format);
        },
        child: const Column(
          children: [
            RadioListTile<PhotoDownloadFormat>(
              key: ValueKey('settings_photo_download_original'),
              title: Text('Original'),
              subtitle: Text(
                'The photo exactly as it was taken. iPhone photos stay HEIC, '
                'which some computers and websites cannot open.',
              ),
              value: PhotoDownloadFormat.original,
            ),
            RadioListTile<PhotoDownloadFormat>(
              key: ValueKey('settings_photo_download_compatible'),
              title: Text('Most compatible (JPEG)'),
              subtitle: Text(
                'HEIC photos download as full-size JPEGs that open anywhere, '
                'keeping the date they were taken. Other photos are '
                'unchanged.',
              ),
              value: PhotoDownloadFormat.compatible,
            ),
          ],
        ),
      ),
    );
  }
}
