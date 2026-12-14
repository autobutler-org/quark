import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/slide_editor_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The slide editor's save state as a bar chip: "Saved", "Save" while edits
/// wait for the autosave, "Saving…" while one is in flight, and "Retry save"
/// after one failed. Tapping it saves now; it is disabled while there is
/// nothing to save or a save is running.
///
/// A phone's bar has no room for the chip; [statusOf] puts the state under
/// the title and the More menu offers the save, from [describe].
///
/// Key prefixes: `slide_editor_save` on the chip.
class SlideSaveStatus extends StatelessWidget {
  /// Shows [state]; [onSave] saves now.
  const SlideSaveStatus({required this.state, required this.onSave, super.key});

  /// Where the presentation stands against the file on the Quark.
  final SlideSaveState state;

  /// Called when the chip is tapped to save.
  final VoidCallback onSave;

  /// The glyph, the word and the longer description for [state], which the
  /// chip and the phone's More menu share.
  static (IconData icon, String label, String tooltip) describe(
    SlideSaveState state,
  ) => switch (state) {
    SlideSaveState.saved => (
      QuarkIcons.cloud_done_outlined,
      'Saved',
      'All changes saved',
    ),
    SlideSaveState.dirty => (QuarkIcons.save, 'Save', 'Save now'),
    SlideSaveState.saving => (
      QuarkIcons.cloud_sync_outlined,
      'Saving…',
      'Saving',
    ),
    SlideSaveState.failed => (
      QuarkIcons.cloud_off_outlined,
      'Retry save',
      Errors.couldNot('save the presentation'),
    ),
  };

  /// [state] as a word for the phone bar's subtitle, after the slide
  /// position (#4230): "Saved", "Edited", "Saving…" or "Not saved".
  static String statusOf(SlideSaveState state) => switch (state) {
    SlideSaveState.saved => 'Saved',
    SlideSaveState.dirty => 'Edited',
    SlideSaveState.saving => 'Saving…',
    SlideSaveState.failed => 'Not saved',
  };

  @override
  Widget build(BuildContext context) {
    final (icon, label, tooltip) = describe(state);
    final canSave =
        state == SlideSaveState.dirty || state == SlideSaveState.failed;
    return QuarkBarChip(
      key: const ValueKey('slide_editor_save'),
      icon: icon,
      label: label,
      tooltip: tooltip,
      onPressed: canSave ? onSave : null,
    );
  }
}
