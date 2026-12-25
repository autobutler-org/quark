import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/lyrics_controller.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the lyrics editor for the track [lyrics] is showing: to add lyrics
/// when it has none, or to fix or remove the ones shown (#5445). Does nothing
/// before a track is loaded.
Future<void> showLyricsEditor(
  BuildContext context, {
  required LyricsController lyrics,
}) async {
  final track = lyrics.track;
  if (track == null) return;
  lyrics.clearSaveError();
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => LyricsEditorDialogHost(
      lyrics: lyrics,
      track: track,
      initialText: lyrics.editText,
      hasTiming: lyrics.synced,
      canRemove: lyrics.canRemove,
    ),
  );
}

/// Bridges [LyricsController] and `quark_widgets`'s
/// [MusicLyricsEditorDialog]: saves or removes [track]'s lyrics through
/// [lyrics] and closes once that worked. Removing asks first.
///
/// [track], [initialText], [hasTiming] and [canRemove] are taken as the
/// editor opens, so the song being edited stays the same when the queue
/// moves on behind the dialog.
class LyricsEditorDialogHost extends StatelessWidget {
  /// Creates the editor for [track], starting with [initialText].
  const LyricsEditorDialogHost({
    required this.lyrics,
    required this.track,
    this.initialText = '',
    this.hasTiming = false,
    this.canRemove = false,
    super.key,
  });

  /// Saves and removes the lyrics, and reports progress and failures.
  final LyricsController lyrics;

  /// The song whose lyrics are edited.
  final MusicTrack track;

  /// The lyrics the editor starts with, empty to add some.
  final String initialText;

  /// Whether [initialText] carries a time before each line.
  final bool hasTiming;

  /// Whether the song has a lyrics file to remove.
  final bool canRemove;

  Future<void> _save(BuildContext context, String text) async {
    final saved = await lyrics.save(track, text);
    if (saved && context.mounted) Navigator.of(context).pop();
  }

  Future<void> _remove(BuildContext context) async {
    final confirmed = await confirmDestructive(
      context,
      title: 'Remove lyrics from this song?',
      body: 'The lyrics go to the trash, where you can get them back.',
      keyPrefix: 'music_lyrics_remove',
      confirmLabel: 'Remove',
    );
    if (!confirmed) return;
    final removed = await lyrics.remove(track);
    if (removed && context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: lyrics,
    builder: (context, _) => MusicLyricsEditorDialog(
      title: initialText.isEmpty ? 'Add lyrics' : 'Edit lyrics',
      subtitle: track.title,
      initialText: initialText,
      hasTiming: hasTiming,
      isSaving: lyrics.isSaving,
      error: lyrics.saveError,
      onSave: (text) => _save(context, text),
      onRemove: canRemove ? () => _remove(context) : null,
      onCancel: () => Navigator.of(context).pop(),
    ),
  );
}
