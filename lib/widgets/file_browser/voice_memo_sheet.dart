import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/voice_memo_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Shows the recorder over Files and records a voice memo into [folder]
/// (#4930). Completes with where the memo landed once it is saved, or null
/// when it was discarded or the sheet closed, which discards it too.
Future<String?> showVoiceMemoSheet(
  BuildContext context, {
  required String folder,
}) => showQuarkSheet<String>(
  context,
  title: 'Record a voice memo',
  builder: (_) => VoiceMemoSheet(folder: folder),
);

/// The recorder sheet's content: owns a [VoiceMemoController], starts
/// recording as it opens, and draws it with [VoiceMemoRecorderPanel]. Stop
/// and save closes the sheet with where the memo landed; Discard and Close
/// close it with null.
class VoiceMemoSheet extends StatefulWidget {
  /// Records into [folder], through the controller [controllerBuilder] makes
  /// (a test's fake), or a real one.
  const VoiceMemoSheet({
    required this.folder,
    this.controllerBuilder,
    super.key,
  });

  /// The folder the memo is saved into.
  final String folder;

  /// Makes the controller, for a test.
  final VoiceMemoController Function(String folder)? controllerBuilder;

  @override
  State<VoiceMemoSheet> createState() => _VoiceMemoSheetState();
}

class _VoiceMemoSheetState extends State<VoiceMemoSheet> {
  late final VoiceMemoController _controller =
      widget.controllerBuilder?.call(widget.folder) ??
      VoiceMemoController(folder: widget.folder);

  @override
  void initState() {
    super.initState();
    unawaited(_controller.start());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final landed = await _controller.stop();
    if (landed != null && mounted) Navigator.of(context).pop(landed);
  }

  Future<void> _cancel() async {
    await _controller.discard();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => VoiceMemoRecorderPanel(
        status: _controller.status,
        elapsed: _controller.elapsed,
        message: _controller.message,
        onStop: _save,
        onCancel: _cancel,
        onRetry: _controller.start,
      ),
    );
  }
}
