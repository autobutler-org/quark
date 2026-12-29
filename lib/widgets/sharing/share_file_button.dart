import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/sharing/show_share_sheet.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the share sheet for the file at [path] on the device [deviceSerial],
/// empty for the internal drive, from a page showing it (#5897).
///
/// [beforeSharing] stores unsaved edits, since a copy is made of the file as
/// saved. False from it stops here, having said why itself.
Future<void> shareOpenFile(
  BuildContext context, {
  required String path,
  required String deviceSerial,
  Future<bool> Function()? beforeSharing,
}) async {
  if (!(await beforeSharing?.call() ?? true) || !context.mounted) return;
  await showShareSheet(
    context,
    deviceSerial: deviceSerial,
    relPath: path,
    name: path.split('/').last,
  );
}

/// The Share button in the bar of a page showing one file, which runs
/// [shareOpenFile].
///
/// Key: `file_share`.
class ShareFileButton extends StatelessWidget {
  /// Creates the button for the file at [path].
  const ShareFileButton({
    required this.path,
    required this.deviceSerial,
    this.beforeSharing,
    super.key,
  });

  /// The file's files-relative path.
  final String path;

  /// The device the file is on, empty for the internal drive.
  final String deviceSerial;

  /// Stores unsaved edits first. Null when the page has none.
  final Future<bool> Function()? beforeSharing;

  @override
  Widget build(BuildContext context) => QuarkBarIconButton(
    key: const ValueKey('file_share'),
    icon: QuarkIcons.share_outlined,
    tooltip: 'Share',
    onPressed: () => shareOpenFile(
      context,
      path: path,
      deviceSerial: deviceSerial,
      beforeSharing: beforeSharing,
    ),
  );
}
