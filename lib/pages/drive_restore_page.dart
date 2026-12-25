import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/drive_restore_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/storage_service.dart' show StorageDevice;
import 'package:quark/utils/backup_run_label.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Restores a Quark that has no account from a backup drive (#5393).
///
/// Opened from the setup page's "Restore everything from this drive". It
/// asks for the Backup Key, shows what the backup holds, and restores. Once
/// the accounts are back it goes to sign-in, which says so; the files are
/// copied in the background and the Storage settings show how far along
/// they are. Leaving at any point before the restore goes back to setup,
/// and nothing has been changed.
class DriveRestorePage extends StatefulWidget {
  /// Creates the page. [serial] is the drive picked on the setup page;
  /// without one the first drive that can restore is used. [controller]
  /// replaces the page's own, for tests.
  const DriveRestorePage({this.serial, this.controller, super.key});

  /// The backup drive's serial.
  final String? serial;

  /// The controller to drive the page with instead of a new one.
  final DriveRestoreController? controller;

  @override
  State<DriveRestorePage> createState() => _DriveRestorePageState();
}

class _DriveRestorePageState extends State<DriveRestorePage> {
  late final DriveRestoreController _controller =
      widget.controller ?? DriveRestoreController();

  @override
  void initState() {
    super.initState();
    final serial = widget.serial;
    if (serial != null && serial.isNotEmpty) _controller.choose(serial);
    _controller.addListener(_onChanged);
    _controller.loadDrives();
  }

  /// The accounts are back: sign-in takes over.
  void _onChanged() {
    if (!mounted || _controller.step != DriveRestoreStep.restored) return;
    context.go(
      Uri(
        path: AppRoutes.login,
        queryParameters: {AppRoutes.loginRestoredParam: '1'},
      ).toString(),
    );
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: ListenableBuilder(
                listenable: _controller,
                builder: (context, _) {
                  final drive = _controller.drive;
                  final summary = _controller.summary;
                  final error = _controller.error;
                  if (!_controller.drivesLoaded) {
                    return const Center(child: QuarkLoader(size: 32));
                  }
                  if (drive == null) {
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          Errors.driveRestoreNoDrive,
                          key: ValueKey('drive_restore_no_drive'),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        FilledButton(
                          key: const ValueKey('drive_restore_look_again'),
                          onPressed: _controller.loadDrives,
                          child: const Text('Look again'),
                        ),
                        TextButton(
                          key: const ValueKey('drive_restore_set_up_new'),
                          onPressed: () => context.go(AppRoutes.setup),
                          child: const Text('Set up as a brand-new Quark'),
                        ),
                      ],
                    );
                  }
                  if (_controller.step == DriveRestoreStep.key ||
                      summary == null) {
                    final key = _controller.key;
                    return DriveRestoreKeyForm(
                      driveName: drive.name,
                      wordsEntered: key.words.length,
                      wordsNeeded: recoveryPhraseWords,
                      unknownWords: key.unknownWords,
                      isChecking: _controller.busy,
                      error: error == null
                          ? null
                          : Errors.driveRestore(error, 'check the backup'),
                      earlierBackups: [
                        for (final run in _controller.earlierRuns)
                          BackupRunItem(id: run, time: backupRunLabel(run)),
                      ],
                      onChanged: _controller.typeKey,
                      onSubmit: key.isComplete ? _controller.checkKey : null,
                      onTryEarlier: (run) => _controller.checkKey(run: run),
                      onCancel: () => context.go(AppRoutes.setup),
                    );
                  }
                  return DriveRestoreConfirmation(
                    driveName: summary.driveName,
                    backupTime: backupRunLabel(summary.run),
                    accounts: summary.accounts,
                    admins: summary.admins,
                    folders: [
                      for (final folder in summary.folders)
                        DriveRestoreFolderItem(
                          name: folder.name,
                          size: StorageDevice.formatBytes(folder.sizeBytes),
                          attached: folder.attached,
                        ),
                    ],
                    totalSize: StorageDevice.formatBytes(summary.restoreBytes),
                    missingToBuiltIn: _controller.missingToBuiltIn,
                    onMissingToBuiltInChanged: _controller.setMissingToBuiltIn,
                    isRestoring: _controller.step != DriveRestoreStep.confirm,
                    error: error == null
                        ? null
                        : Errors.driveRestore(error, 'restore from the backup'),
                    onRestore: _controller.restore,
                    onBack: _controller.back,
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
