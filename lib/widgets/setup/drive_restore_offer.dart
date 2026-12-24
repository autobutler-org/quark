import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/drive_restore_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/drive_restore_labels.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The setup page's offer to restore from a backup drive (#5393).
///
/// Asks the Quark which backup drives are plugged in, again every few
/// seconds so a drive plugged in while the page is open shows up, and again
/// when the active Quark changes. Draws a [DriveRestoreFoundCard] for each
/// and nothing when there is none. "Restore everything from this drive"
/// opens the restore wizard.
class DriveRestoreOffer extends StatefulWidget {
  /// Creates the offer. [controller] replaces the widget's own, for tests.
  const DriveRestoreOffer({this.controller, super.key});

  /// The controller to list drives with instead of a new one.
  final DriveRestoreController? controller;

  /// How often the Quark is asked for its backup drives.
  static const Duration pollInterval = Duration(seconds: 5);

  @override
  State<DriveRestoreOffer> createState() => _DriveRestoreOfferState();
}

class _DriveRestoreOfferState extends State<DriveRestoreOffer> {
  late final DriveRestoreController _controller =
      widget.controller ?? DriveRestoreController();
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    AppSettings.instance.activeHostNotifier.addListener(_load);
    _load();
    _poll = Timer.periodic(DriveRestoreOffer.pollInterval, (_) => _load());
  }

  void _load() {
    if (AppSettings.instance.activeHost == null) return;
    _controller.loadDrives();
  }

  @override
  void dispose() {
    _poll?.cancel();
    AppSettings.instance.activeHostNotifier.removeListener(_load);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final drive in _controller.drives) ...[
            DriveRestoreFoundCard(
              id: _controller.drives.length == 1 ? null : drive.serial,
              driveName: drive.name,
              lastBackup: driveRestoreDate(drive.lastBackupAt),
              unavailableReason: driveRestoreUnavailable(drive),
              onRestore: () => context.go(
                Uri(
                  path: AppRoutes.driveRestore,
                  queryParameters: {'drive': drive.serial},
                ).toString(),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ],
      ),
    );
  }
}
