import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/offsite_backup_controller.dart';
import 'package:quark/models/offsite_backup.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/offsite_backup_text.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/storage_devices/offsite_backup_setup_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The off-site copy on the Storage tab (#5387): an [OffsiteBackupCard] fed
/// by an [OffsiteBackupController], with the setup dialog behind Set up and
/// Change and a confirmation behind Turn off. Shown to admins only; every
/// call it makes is admin-only on the Quark.
///
/// Keys: the card's own, and `offsite_turn_off_confirm` and
/// `offsite_turn_off_cancel` on the confirmation.
class OffsiteBackupSection extends StatefulWidget {
  /// Creates the section. [controller] and [events] are for tests; by
  /// default it owns a controller on the app's event stream.
  const OffsiteBackupSection({
    this.controller,
    this.events,
    this.now,
    super.key,
  });

  /// The controller to show instead of one the section owns.
  final OffsiteBackupController? controller;

  /// The event stream the owned controller listens to.
  final Stream<FileEvent>? events;

  /// The clock the "last copy" line is written against. Defaults to now.
  final DateTime Function()? now;

  @override
  State<OffsiteBackupSection> createState() => _OffsiteBackupSectionState();
}

class _OffsiteBackupSectionState extends State<OffsiteBackupSection> {
  late final OffsiteBackupController _controller =
      widget.controller ?? OffsiteBackupController(events: widget.events);

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  Future<void> _setUp() => QuarkWidget.showDialog<bool>(
    context,
    builder: (_) => OffsiteBackupSetupDialog(
      status: _controller.status,
      save: _controller.save,
    ),
  );

  Future<void> _turnOff() async {
    final confirmed = await QuarkWidget.showDialog<bool>(
      context,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: 'Turn off the copy away from home?',
        body:
            'Quark will stop copying and forget the keys for your storage. '
            'What is already there stays until you delete it with your '
            'storage provider. Keep your Backup Recovery Key if you want to '
            'be able to open it.',
        confirmLabel: 'Turn off',
        keyPrefix: 'offsite_turn_off',
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (confirmed == true) await _controller.turnOff();
  }

  @override
  Widget build(BuildContext context) {
    final localizations = MaterialLocalizations.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final status = _controller.status;
        final error = _controller.error;
        final now = (widget.now ?? DateTime.now)();
        final configured = status?.configured == true;
        final idle = !_controller.isWorking;
        return OffsiteBackupCard(
          headline: status == null
              ? null
              : OffsiteBackupText.headline(status, now, localizations),
          detail: status == null
              ? null
              : OffsiteBackupText.detail(status, now, localizations),
          tone: status == null
              ? OffsiteBackupTone.neutral
              : OffsiteBackupText.tone(status),
          isCopying:
              _controller.isWorking ||
              status?.state == OffsiteCopyState.copying,
          isLoading: _controller.isLoading,
          error: error == null
              ? null
              : Errors.message(error, 'update the off-site copy'),
          onSetUp: status != null && !configured ? _setUp : null,
          onBackUpNow:
              configured &&
                  idle &&
                  status?.state != OffsiteCopyState.copying &&
                  status?.needsAccessKeys != true
              ? _controller.backUpNow
              : null,
          onChange: configured && idle ? _setUp : null,
          onTurnOff: configured && idle ? _turnOff : null,
        );
      },
    );
  }
}
