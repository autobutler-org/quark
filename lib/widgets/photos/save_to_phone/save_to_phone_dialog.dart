import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/save_to_phone_controller.dart';
import 'package:quark/models/save_to_phone.dart';
import 'package:quark/widgets/photos/save_to_phone/save_to_phone_progress_view.dart';
import 'package:quark/widgets/photos/save_to_phone/save_to_phone_result_view.dart';

/// The dialog a Save to phone or Restore to this phone run lives in
/// (#4167): it starts [controller] as it opens, shows how far it has got
/// with a Cancel, and ends on what was saved, skipped and why anything
/// failed.
///
/// It cannot be dismissed while the run is going, so the run is never left
/// going with nothing on screen; Cancel stops it once the files being saved
/// are done.
///
/// Key prefixes: `save_to_phone_cancel` and `save_to_phone_close` on the
/// actions.
class SaveToPhoneDialog extends StatefulWidget {
  /// Creates the dialog over [controller], which it disposes.
  const SaveToPhoneDialog({
    required this.title,
    required this.controller,
    super.key,
  });

  /// The dialog's title, which names what is being saved.
  final String title;

  /// The run.
  final SaveToPhoneController controller;

  /// Saves what [items] finds to the phone in a dialog titled [title].
  static Future<void> show(
    BuildContext context, {
    required String title,
    required Future<List<SaveToPhoneItem>> Function() items,
  }) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => SaveToPhoneDialog(
      title: title,
      controller: SaveToPhoneController(items: items),
    ),
  );

  @override
  State<SaveToPhoneDialog> createState() => _SaveToPhoneDialogState();
}

class _SaveToPhoneDialogState extends State<SaveToPhoneDialog> {
  SaveToPhoneController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(_c.start());
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _c,
      builder: (context, _) {
        final running = _c.isRunning;
        return PopScope(
          canPop: !running,
          child: AlertDialog(
            title: Text(widget.title),
            content: SizedBox(
              width: 480,
              child: running
                  ? SaveToPhoneProgressView(
                      isPreparing: _c.phase == SaveToPhonePhase.preparing,
                      isCanceling: _c.isCanceling,
                      done: _c.done,
                      total: _c.total,
                      saved: _c.saved,
                      skipped: _c.skipped,
                      progress: _c.progress,
                    )
                  : SaveToPhoneResultView(
                      phase: _c.phase,
                      saved: _c.saved,
                      skipped: _c.skipped,
                      failures: _c.failures,
                      error: _c.error,
                    ),
            ),
            actions: [
              if (running)
                TextButton(
                  key: const ValueKey('save_to_phone_cancel'),
                  onPressed: _c.isCanceling ? null : _c.cancel,
                  child: const Text('Cancel'),
                )
              else
                TextButton(
                  key: const ValueKey('save_to_phone_close'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Close'),
                ),
            ],
          ),
        );
      },
    );
  }
}
