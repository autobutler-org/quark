import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/computer_background_controller.dart';
import 'package:quark/controllers/computer_backup_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart'
    show PhoneBackupDevicePicker;
import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/computer_backup_files.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/computer_backup_verdict.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/utils/windows_paths.dart';
import 'package:quark/widgets/device_upload_picker.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Back up folders from this computer section of Settings (#5574, #5575): the
/// package [ComputerBackupPanel] over [ComputerBackupController].
///
/// App-coupled: it reads and drives the controller, asks before backup is
/// turned off or a folder is removed, opens the **Upload to device** sheet,
/// the rename dialog and the lists of files that were not copied and of those
/// deleted on the Quark, and words
/// a failure with [Errors]. Shown in the desktop apps only.
///
/// Keys: the panel's, `computer_backup_off_confirm` and
/// `computer_backup_off_cancel` on the question before backup is turned off,
/// and `computer_backup_remove_confirm` and `computer_backup_remove_cancel`
/// on the one before a folder is removed.
///
/// ```dart
/// if (ComputerBackupController.instance.isSupported)
///   const ComputerBackupSection()
/// ```
class ComputerBackupSection extends StatefulWidget {
  /// Creates the section over [controller],
  /// [ComputerBackupController.instance] unless a test passes its own.
  const ComputerBackupSection({
    super.key,
    this.controller,
    this.background,
    this.pickDevice,
  });

  /// The controller the section reads and drives.
  final ComputerBackupController? controller;

  /// Keeps the app running with its window closed (#5578),
  /// [ComputerBackgroundController.instance] unless a test passes its own.
  final ComputerBackgroundController? background;

  /// Asks which storage device to use. A test passes its own; null opens
  /// the **Upload to device** sheet.
  final PhoneBackupDevicePicker? pickDevice;

  @override
  State<ComputerBackupSection> createState() => ComputerBackupSectionState();
}

/// The state of [ComputerBackupSection]: the sentence about the last folder
/// that could not be added.
class ComputerBackupSectionState extends State<ComputerBackupSection> {
  late final ComputerBackupController _controller =
      widget.controller ?? ComputerBackupController.instance;
  late final ComputerBackgroundController _background =
      widget.background ?? ComputerBackgroundController.instance;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load());
  }

  Future<UploadTarget?> _pick(
    List<UploadTarget> targets,
    UploadTarget initial,
    String? notice,
  ) async {
    final pick = widget.pickDevice;
    if (pick != null) return pick(targets, initial, notice);
    if (!mounted) return null;
    return showDeviceUploadPicker(
      context,
      targets,
      initial: initial,
      notice: notice,
    );
  }

  /// Runs a change that lists the storage devices, and says so when they
  /// cannot be listed.
  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'load your storage devices'));
      }
    }
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String keyPrefix,
    required String confirmLabel,
  }) async =>
      await QuarkWidget.showDialog<bool>(
        context,
        builder: (dialogContext) => ConfirmDeleteDialog(
          title: title,
          body: body,
          keyPrefix: keyPrefix,
          confirmLabel: confirmLabel,
          destructive: false,
          onConfirm: () => Navigator.of(dialogContext).pop(true),
          onCancel: () => Navigator.of(dialogContext).pop(false),
        ),
      ) ??
      false;

  Future<void> _setEnabled(bool enabled) async {
    if (!enabled &&
        !await _confirm(
          title: ComputerBackupText.turnOffTitle,
          body: ComputerBackupText.turnOffBody,
          keyPrefix: 'computer_backup_off',
          confirmLabel: 'Stop backing up',
        )) {
      return;
    }
    await _change(() => _controller.setEnabled(enabled, pick: _pick));
  }

  Future<void> _addFolder(String? shortcut) => _choose(
    () => _controller.addFolder(
      startIn: shortcut == null
          ? null
          : _controller.shortcuts[ComputerFolderShortcut.values.byName(
              shortcut,
            )],
    ),
  );

  /// Lets the person choose a folder, and says why it won't do.
  Future<void> _choose(Future<ComputerFolderRefusal?> Function() choose) async {
    setState(() => _error = null);
    String? error;
    try {
      final refusal = await choose();
      if (refusal != null) error = Errors.computerFolderRefusal(refusal);
    } catch (e) {
      error = Errors.message(e, 'add the folder');
    }
    if (mounted) setState(() => _error = error);
  }

  Future<void> _removeFolder(String path) async {
    final folder = _controller.settings.folders
        .where((folder) => folder.path == path)
        .firstOrNull;
    if (folder != null &&
        await _confirm(
          title: ComputerBackupText.removeTitle(folder.name),
          body: ComputerBackupText.removeBody,
          keyPrefix: 'computer_backup_remove',
          confirmLabel: 'Stop backing up',
        )) {
      await _controller.removeFolder(path);
    }
  }

  Future<void> _rename() async {
    var saving = false;
    String? error;
    await QuarkWidget.showDialog<void>(
      context,
      builder: (_) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => QuarkNameDialog(
          title: 'Name of this computer',
          label: 'Name',
          submitLabel: 'Save',
          initialName: _controller.settings.computerName,
          maxLength: ComputerBackupConfig.maxNameLength,
          isSubmitting: saving,
          error: error,
          onCancel: () => Navigator.of(dialogContext).pop(),
          onSubmit: (name) async {
            setDialogState(() {
              saving = true;
              error = null;
            });
            try {
              await _controller.setComputerName(name);
              if (dialogContext.mounted) Navigator.of(dialogContext).pop();
            } catch (e) {
              if (!dialogContext.mounted) return;
              setDialogState(() {
                saving = false;
                error = Errors.message(e, 'change the name');
              });
            }
          },
        ),
      ),
    );
  }

  Future<void> _answer(bool yes) async {
    switch (_controller.status.phase) {
      case ComputerBackupPhase.confirmCopy when yes:
        await _controller.confirmCopy();
      case ComputerBackupPhase.confirmMetered when yes:
        await _controller.confirmMetered();
      case ComputerBackupPhase.nameTaken when yes:
        await _controller.useExistingFolder();
      case ComputerBackupPhase.nameTaken:
        await _rename();
      case ComputerBackupPhase.copyMissing when yes:
        await _controller.backUpAgain();
      default:
        _controller.decline();
    }
  }

  Future<void> _showSkipped(
    ComputerBackupRun run,
  ) => QuarkWidget.showDialog<void>(
    context,
    builder: (dialogContext) => ComputerBackupSkippedDialog(
      items: [
        for (final item in run.listed)
          ComputerBackupSkippedItem(
            path: shownPath(item.path),
            reason: Errors.computerBackupSkip(item.reason),
          ),
      ],
      total: run.notCopied,
      // One that is too large stays so however often it is tried.
      onRetry:
          run.listed.any((item) => item.reason != ComputerBackupSkip.tooLarge)
          ? () {
              Navigator.of(dialogContext).pop();
              unawaited(
                _controller.retry([for (final item in run.listed) item.path]),
              );
            }
          : null,
      onClose: () => Navigator.of(dialogContext).pop(),
    ),
  );

  /// Lists the files deleted on the Quark (#5579) until none is left, since
  /// one that is backed up again leaves the list.
  Future<void> _showDeleted() => QuarkWidget.showDialog<void>(
    context,
    builder: (dialogContext) => ListenableBuilder(
      listenable: _controller,
      builder: (_, _) {
        final paths = _controller.deletedOnQuark.toList()..sort();
        void close() => Navigator.of(dialogContext).pop();
        void backUp(List<String> some) {
          if (some.length == paths.length) close();
          unawaited(_controller.backUpDeleted(some));
        }

        return ComputerBackupSkippedDialog(
          title: ComputerBackupText.deletedTitle,
          items: [
            for (final path in paths.take(ComputerBackupConfig.maxListedSkips))
              ComputerBackupSkippedItem(
                path: shownPath(path),
                reason: ComputerBackupText.deletedReason,
              ),
          ],
          total: paths.length,
          retryItemLabel: 'Back up again',
          onRetryItem: (shown) => backUp([
            for (final path in paths)
              if (shownPath(path) == shown) path,
          ]),
          retryLabel: 'Back up all again',
          onRetry: paths.length < 2 ? null : () => backUp(paths),
          onClose: close,
        );
      },
    ),
  );

  /// How the backup stands, null before there is anything to say.
  BackupStatusDeviceItem? _summary(ComputerBackupStatus status) {
    final report = _controller.report;
    if (report == null || (status.lastRun == null && !_controller.hasLooked)) {
      return null;
    }
    final now = _controller.now;
    return computerBackupVerdict(
      report: report,
      state: computerBackupStateOf(
        report,
        now: now,
        isDriveOnline: status.phase != ComputerBackupPhase.needsDevice,
      ),
      now: now,
      isThisDevice: true,
      isCurrent:
          _controller.hasLooked &&
          status.phase != ComputerBackupPhase.interrupted,
    ).asDevice(id: 'this_computer', name: report.name, isThisDevice: true);
  }

  static const _shortcutLabels = {
    ComputerFolderShortcut.downloads: 'Downloads',
    ComputerFolderShortcut.documents: 'Documents',
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final settings = _controller.settings;
      final status = _controller.status;
      final run = status.lastRun;
      final serial = settings.serial ?? '';
      return QuarkSection(
        title: ComputerBackupText.title,
        child: ComputerBackupPanel(
          enabled: settings.enabled,
          onEnabledChanged: _setEnabled,
          folders: [
            for (final folder in settings.folders)
              ComputerBackupFolderItem(
                id: folder.path,
                name: folder.name,
                path: shownPath(folder.path),
                note: switch (_controller.scanOf(folder.path)) {
                  final scan? => ComputerBackupText.folderNote(
                    scan.state,
                    leftOut: scan.leftOut,
                  ),
                  null => null,
                },
                // A Mac opens only the folders the person chose, and can
                // forget one.
                canChooseAgain:
                    defaultTargetPlatform == TargetPlatform.macOS &&
                    _controller.scanOf(folder.path)?.state ==
                        ComputerFolderState.unreadable,
              ),
          ],
          onRemoveFolder: _removeFolder,
          onChooseFolderAgain: (path) =>
              _choose(() => _controller.chooseFolderAgain(path)),
          keepsRunning: _background.isSupported ? settings.keepRunning : null,
          onKeepsRunningChanged: _controller.setKeepRunning,
          onQuit: _background.quit,
          shortcuts: {
            for (final shortcut in _controller.shortcuts.keys)
              shortcut.name: _shortcutLabels[shortcut]!,
          },
          onAddFolder: _addFolder,
          computerName: settings.computerName,
          onRename: status.isBusy ? null : _rename,
          deviceName: !_controller.canChooseDevice
              ? null
              : _controller.deviceName ??
                    (serial.isEmpty
                        ? ComputerBackupText.builtInStorage
                        : serial),
          onChooseDevice: status.isBusy
              ? null
              : () => _change(() => _controller.chooseDevice(pick: _pick)),
          summary: _summary(status),
          onRetryAll: () => _controller.retry([
            for (final item in _controller.notCopied) item.path,
          ]),
          status: ComputerBackupText.status(status),
          isBusy: status.isBusy,
          progress:
              status.phase == ComputerBackupPhase.running && status.total > 0
              ? status.backedUp / status.total
              : null,
          question: ComputerBackupText.question(status, settings.computerName),
          onAnswer: _answer,
          onBackUpNow: _controller.run,
          onStop: _controller.stop,
          skipped: [
            if (run != null && run.waiting > 0)
              ComputerBackupText.waiting(run.waiting),
          ],
          onShowSkipped: run == null || run.listed.isEmpty
              ? null
              : () => _showSkipped(run),
          onShowDeleted: _controller.deletedOnQuark.isEmpty
              ? null
              : _showDeleted,
          error: _error,
        ),
      );
    },
  );
}
