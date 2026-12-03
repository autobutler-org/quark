import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_free_up_controller.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Free up space on this phone (#4168): the scope, the favorites switch,
/// the one confirmation that names the count and size, and afterwards what
/// the phone actually removed.
///
/// App-coupled: it drives [PhoneFreeUpController], which checks the ledger
/// when the dialog opens and asks the Quark again before the phone is asked
/// to delete anything, and words a failure with [Errors].
///
/// Keys: `phone_free_up_older`, `phone_free_up_everything` on the scope
/// choices, `phone_free_up_favorites` on the favorites switch,
/// `phone_free_up_message` on the sentence that confirms or reports,
/// `phone_free_up_close` and `phone_free_up_delete` on the buttons.
///
/// ```dart
/// QuarkWidget.showDialog<void>(
///   context,
///   builder: (_) => const PhoneFreeUpDialog(),
/// );
/// ```
class PhoneFreeUpDialog extends StatefulWidget {
  /// Creates the dialog over [controller], a new [PhoneFreeUpController]
  /// unless a test passes its own.
  const PhoneFreeUpDialog({super.key, this.controller});

  /// The controller the dialog reads and drives.
  final PhoneFreeUpController? controller;

  @override
  State<PhoneFreeUpDialog> createState() => PhoneFreeUpDialogState();
}

/// The state of [PhoneFreeUpDialog]: the controller it owns when none was
/// passed, and the check it starts on opening.
class PhoneFreeUpDialogState extends State<PhoneFreeUpDialog> {
  late final PhoneFreeUpController _controller =
      widget.controller ?? PhoneFreeUpController();

  @override
  void initState() {
    super.initState();
    unawaited(_controller.check());
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final phase = c.phase;
        final size = StorageDevice.formatBytes;
        final message = switch (phase) {
          PhoneFreeUpPhase.idle ||
          PhoneFreeUpPhase.checking => PhoneBackupText.freeUpChecking,
          PhoneFreeUpPhase.ready || PhoneFreeUpPhase.deleting =>
            c.count == 0
                ? PhoneBackupText.freeUpNothing
                : PhoneBackupText.freeUpConfirm(c.count, size(c.bytes)),
          PhoneFreeUpPhase.freed => PhoneBackupText.freeUpDone(
            c.freedCount,
            size(c.freedBytes),
          ),
          PhoneFreeUpPhase.canceled => PhoneBackupText.freeUpCanceled,
          PhoneFreeUpPhase.unconfirmed => PhoneBackupText.freeUpUnconfirmed,
          PhoneFreeUpPhase.unsupported => PhoneBackupText.freeUpUnsupported,
          PhoneFreeUpPhase.failed => Errors.message(c.error, 'free up space'),
        };
        final canDelete =
            c.count > 0 &&
            (phase == PhoneFreeUpPhase.ready ||
                phase == PhoneFreeUpPhase.canceled);
        return QuarkWidget.alertDialog(
          title: const Text(PhoneBackupText.freeUp),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              QuarkSegmentedChoice<PhoneFreeUpScope>(
                segments: const [
                  ButtonSegment(
                    value: PhoneFreeUpScope.olderThan30Days,
                    label: Text(
                      PhoneBackupText.freeUpOlder,
                      key: ValueKey('phone_free_up_older'),
                    ),
                  ),
                  ButtonSegment(
                    value: PhoneFreeUpScope.everything,
                    label: Text(
                      PhoneBackupText.freeUpEverything,
                      key: ValueKey('phone_free_up_everything'),
                    ),
                  ),
                ],
                selected: c.scope,
                onChanged: c.setScope,
              ),
              SettingsRow.toggle(
                key: const ValueKey('phone_free_up_favorites'),
                title: const Text(PhoneBackupText.freeUpFavorites),
                subtitle: const Text(PhoneBackupText.freeUpFavoritesDetail),
                value: c.includeFavorites,
                flush: true,
                onChanged: c.isBusy ? null : c.setIncludeFavorites,
              ),
              SizedBox(height: tokens.spacingSm),
              if (c.isBusy) ...[
                const Center(child: QuarkLoader(size: 20)),
                SizedBox(height: tokens.spacingSm),
              ],
              Text(
                message,
                key: const ValueKey('phone_free_up_message'),
                style: phase == PhoneFreeUpPhase.failed
                    ? TextStyle(color: tokens.error)
                    : null,
              ),
            ],
          ),
          actions: [
            TextButton(
              key: const ValueKey('phone_free_up_close'),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
            FilledButton(
              key: const ValueKey('phone_free_up_delete'),
              style: FilledButton.styleFrom(
                backgroundColor: tokens.error,
                foregroundColor: tokens.errorForeground,
              ),
              onPressed: canDelete ? c.freeUp : null,
              child: const Text(PhoneBackupText.freeUpDelete),
            ),
          ],
        );
      },
    );
  }
}
