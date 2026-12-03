import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/widgets.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/local_trust_overrides_stub.dart'
    if (dart.library.io) 'package:quark/services/local_trust_overrides_io.dart';
import 'package:quark/services/phone_backup_platform.dart';
import 'package:quark/utils/phone_backup_config.dart';

/// Reports a background run's progress to Android: the notification's
/// [title] and [text], and whether the run is long enough to need a
/// foreground service.
typedef PhoneBackupProgressReport =
    Future<void> Function({
      required String title,
      required String text,
      required bool foreground,
    });

/// What Android's background wake runs (#4165): one ordinary backup run in
/// a Flutter engine of its own, while Quark is closed or in the background.
///
/// `PhoneBackupWorker.kt` starts the engine at `phoneBackupBackgroundMain`
/// in `main.dart`, which calls [main]. The run is the same
/// [PhoneBackupController.run] the app makes, so it honors Wi-Fi only and
/// Only while charging, and the lock it takes keeps it from overlapping a
/// run the app is making.
abstract final class PhoneBackupBackground {
  /// Loads the settings, runs once, and tells Android it is done. Android
  /// sends `stop` when it ends the work early, which cancels the run.
  static Future<void> main() async {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    final controller = PhoneBackupController();
    phoneBackupChannel.setMethodCallHandler((call) async {
      if (call.method == 'stop') controller.cancel();
    });
    try {
      await AppSettings.instance.load();
      // The home Quark serves a self-signed certificate.
      installLocalTrustHttpOverrides();
      await wake(controller, report: PhoneBackupPlatform.progress);
    } catch (e) {
      debugPrint('[phone_backup_background.dart] Wake failed: $e');
    } finally {
      await PhoneBackupPlatform.finished();
      controller.dispose();
    }
  }

  /// Runs [controller] once for a wake and [report]s each change in its
  /// progress while it runs.
  static Future<void> wake(
    PhoneBackupController controller, {
    required PhoneBackupProgressReport report,
  }) async {
    String? reported;
    void onChange() {
      final status = controller.status;
      if (status.phase != PhoneBackupPhase.running || status.total == 0) {
        return;
      }
      final text = PhoneBackupText.notification(status);
      if (text == reported) return;
      reported = text;
      unawaited(
        report(
          title: PhoneBackupText.title,
          text: text,
          foreground: needsForeground(status),
        ),
      );
    }

    controller.addListener(onChange);
    try {
      await controller.load();
      await controller.run();
    } finally {
      controller.removeListener(onChange);
    }
  }

  /// Whether a run at [status] still has more than
  /// [PhoneBackupConfig.foregroundServiceThreshold] files to go.
  static bool needsForeground(PhoneBackupStatus status) =>
      status.total - status.backedUp - status.failed - status.waitingOnICloud >
      PhoneBackupConfig.foregroundServiceThreshold;
}
