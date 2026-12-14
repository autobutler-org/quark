import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/remote_access_diagnostics_controller.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/remote_access_report.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Quark's remote access in detail, folded under "Details for support"
/// on Quark admin › Network (#3613): turned on and actually connected apart,
/// its status and last problem, setup, last connected and failed, Test
/// connection, and Copy report. Opening it reads the details.
///
/// Keys: `remote_access_details` on the fold, and those of
/// [RemoteAccessDiagnosticsPanel].
class QuarkRemoteAccessDiagnosticsCard extends StatelessWidget {
  /// Creates the card over [controller].
  const QuarkRemoteAccessDiagnosticsCard({
    required this.controller,
    required this.appVersion,
    super.key,
  });

  /// Reads the details and runs the test.
  final RemoteAccessDiagnosticsController controller;

  /// This app's version, for the report.
  final String appVersion;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => ExpansionTile(
        key: const ValueKey('remote_access_details'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        title: const Text('Details for support'),
        onExpansionChanged: (open) {
          if (open && controller.diagnostics == null && !controller.isLoading) {
            unawaited(controller.load());
          }
        },
        children: [
          RemoteAccessDiagnosticsPanel(
            diagnostics: controller.lines,
            isLoading: controller.isLoading,
            isTesting: controller.isTesting,
            error: controller.error,
            onTestConnection: () => unawaited(controller.test()),
            onCopyReport: controller.diagnostics == null
                ? null
                : () {
                    final report = controller.report(
                      appVersion: appVersion,
                      platform: reportPlatform(),
                    );
                    if (report == null) return;
                    unawaited(
                      copyToClipboard(
                        context,
                        report,
                        message: 'Report copied',
                      ),
                    );
                  },
            copyUnavailableReason: clipboardUnavailableReason,
          ),
        ],
      ),
    );
  }
}
