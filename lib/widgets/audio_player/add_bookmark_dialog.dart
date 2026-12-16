import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/audio_bookmarks_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/playback_time.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Asks for a bookmark's note, which may be left empty, and stores the
/// bookmark at [position] through [bookmarks] (#4931). It closes once the
/// Quark has the bookmark, and stays open saying why when it refuses it.
///
/// Its own state is the request in flight and its refusal; the bookmark
/// itself lands in [bookmarks].
class AddBookmarkDialog extends StatefulWidget {
  /// Creates the dialog bookmarking [position].
  const AddBookmarkDialog({
    required this.bookmarks,
    required this.position,
    super.key,
  });

  /// Where the bookmark goes.
  final AudioBookmarksController bookmarks;

  /// The position marked, taken when the button was pressed.
  final Duration position;

  @override
  State<AddBookmarkDialog> createState() => _AddBookmarkDialogState();
}

class _AddBookmarkDialogState extends State<AddBookmarkDialog> {
  bool _saving = false;
  String? _error;

  Future<void> _save(String note) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.bookmarks.add(widget.position, note);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = Errors.message(e, 'add the bookmark');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return QuarkNameDialog(
      key: const ValueKey('audio_player_bookmark_dialog'),
      title: 'Bookmark at ${formatPlaybackTime(widget.position)}',
      label: 'Note (optional)',
      submitLabel: 'Add',
      maxLength: 500,
      allowEmpty: true,
      isSubmitting: _saving,
      error: _error,
      onSubmit: _save,
      onCancel: () => Navigator.of(context).pop(),
    );
  }
}
