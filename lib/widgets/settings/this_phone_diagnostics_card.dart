import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/remote_access_diagnostics_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/remote_access_diagnostics.dart';
import 'package:quark/utils/remote_access_report.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// This phone's remote access in detail, folded under "Details for support"
/// below the remote access switch on Settings › General (#3613): whether it
/// is set up, paused or waiting to set up again, the last setup attempt,
/// its own remote access and when it last connected or failed, the route in
/// use, what the Quark last said, Test connection, and Copy report.
///
/// Keys: `this_phone_remote_access_details` on the fold, and those of
/// [RemoteAccessDiagnosticsPanel].
class ThisPhoneDiagnosticsCard extends StatelessWidget {
  /// Creates the card over [connection], [ConnectionController.instance]
  /// unless a test passes its own.
  const ThisPhoneDiagnosticsCard({
    required this.appVersion,
    this.connection,
    super.key,
  });

  /// This app's version, for the report.
  final String appVersion;

  /// The controller the card reads and tests through.
  final ConnectionController? connection;

  /// How long Copy report waits for the Quark's version before leaving it
  /// out: away from home the Quark may not answer at all.
  static const _versionTimeout = Duration(seconds: 3);

  Future<void> _copyReport(
    BuildContext context,
    ConnectionController connection,
  ) async {
    final version = await readQuarkVersion().timeout(
      _versionTimeout,
      onTimeout: () => null,
    );
    if (!context.mounted) return;
    final settings = AppSettings.instance;
    final report = phoneRemoteAccessReport(
      lines: phoneDiagnosticsOf(connection),
      setupLog: connection.setupLog,
      host: settings.activeHostEntry,
      username: settings.username,
      appVersion: appVersion,
      quarkVersion: version,
      platform: reportPlatform(),
      now: DateTime.now(),
    );
    await copyToClipboard(context, report, message: 'Report copied');
  }

  @override
  Widget build(BuildContext context) {
    final connection = this.connection ?? ConnectionController.instance;
    return ListenableBuilder(
      listenable: connection,
      builder: (context, _) => ExpansionTile(
        key: const ValueKey('this_phone_remote_access_details'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        title: const Text('Details for support'),
        children: [
          RemoteAccessDiagnosticsPanel(
            diagnostics: phoneDiagnosticsOf(connection),
            isTesting: connection.isTesting,
            onTestConnection: () => unawaited(connection.testConnection()),
            onCopyReport: () => unawaited(_copyReport(context, connection)),
            copyUnavailableReason: clipboardUnavailableReason,
          ),
        ],
      ),
    );
  }
}
