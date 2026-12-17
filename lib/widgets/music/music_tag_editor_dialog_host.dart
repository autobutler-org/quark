import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_tag_editor_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the audio metadata editor dialog for [controller] and returns true
/// when the user saved changes (#4370).
Future<bool> showMusicTagEditor(
  BuildContext context, {
  required MusicTagEditorController controller,
  String title = 'Edit info',
  String? subtitle,
  bool disposeController = true,
}) async {
  try {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => MusicTagEditorDialogHost(
        controller: controller,
        title: title,
        subtitle: subtitle,
      ),
    );
    return saved == true;
  } finally {
    if (disposeController) controller.dispose();
  }
}

/// Bridges [MusicTagEditorController] and `quark_widgets`'s
/// [MusicTagEditorDialog], showing loading and error states via [Errors] and
/// closing with `true` once a save succeeds.
class MusicTagEditorDialogHost extends StatefulWidget {
  /// Creates a dialog host backed by [controller].
  const MusicTagEditorDialogHost({
    required this.controller,
    this.title = 'Edit info',
    this.subtitle,
    super.key,
  });

  /// Controller owning tag load and save state.
  final MusicTagEditorController controller;

  /// Heading shown in the dialog.
  final String title;

  /// Optional subtitle under [title]. When null on an album edit, defaults to
  /// the loaded track count.
  final String? subtitle;

  @override
  State<MusicTagEditorDialogHost> createState() =>
      _MusicTagEditorDialogHostState();
}

class _MusicTagEditorDialogHostState extends State<MusicTagEditorDialogHost> {
  @override
  void initState() {
    super.initState();
    widget.controller.load();
  }

  Future<void> _save(MusicTagPatch patch) async {
    final ok = await widget.controller.save(patch);
    if (ok && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  void _cancel() {
    if (mounted) Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        if (c.loading) {
          return AlertDialog(
            title: Text(widget.title),
            content: const SizedBox(
              height: 72,
              child: Center(child: QuarkLoader()),
            ),
            actions: [
              TextButton(onPressed: _cancel, child: const Text('Cancel')),
            ],
          );
        }
        if (c.loadError != null || c.unsupportedReason != null) {
          final message =
              c.unsupportedReason ??
              Errors.message(c.loadError, 'load the track info');
          return AlertDialog(
            title: Text(widget.title),
            content: Text(message),
            actions: [
              TextButton(onPressed: _cancel, child: const Text('Close')),
              if (c.loadError != null)
                FilledButton(onPressed: c.load, child: const Text('Try again')),
            ],
          );
        }
        final subtitle =
            widget.subtitle ??
            (c.isAlbumEdit
                ? '${c.trackCount} ${c.trackCount == 1 ? 'track' : 'tracks'}'
                : null);
        return MusicTagEditorDialog(
          title: widget.title,
          subtitle: subtitle,
          initial: c.initial ?? const MusicTagValues(),
          isSubmitting: c.isSubmitting,
          error: c.saveError == null
              ? null
              : Errors.message(c.saveError, 'save the track info'),
          onSave: _save,
          onCancel: _cancel,
        );
      },
    );
  }
}
