import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';

/// Prompts the user for a playlist name (create or rename) and returns the
/// trimmed name, or null when canceled.
Future<String?> showPlaylistNameDialog(
  BuildContext context, {
  required String title,
  required String submitLabel,
  String initialName = '',
}) => showDialog<String>(
  context: context,
  builder: (_) => PlaylistNameDialog(
    title: title,
    submitLabel: submitLabel,
    initialName: initialName,
  ),
);

/// Dialog for entering a valid playlist name (#4371).
///
/// Keys: `music_playlist_name_input` on the text field and
/// `music_playlist_name_submit` on the primary action button.
class PlaylistNameDialog extends StatefulWidget {
  /// Creates a name dialog with [title] and [submitLabel].
  const PlaylistNameDialog({
    required this.title,
    required this.submitLabel,
    this.initialName = '',
    super.key,
  });

  /// Dialog heading, such as "New playlist" or "Rename playlist".
  final String title;

  /// Primary action button text, such as "Create" or "Rename".
  final String submitLabel;

  /// Pre-filled text when renaming an existing playlist.
  final String initialName;

  @override
  State<PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

class _PlaylistNameDialogState extends State<PlaylistNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String? _validate(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return Errors.nameBlank;
    if (trimmed.contains('/')) return Errors.nameHasSlash;
    if (trimmed.contains('\\') || trimmed.startsWith('.')) {
      return Errors.playlistNameInvalid;
    }
    if (trimmed.length > 200) return Errors.nameTooLong;
    return null;
  }

  void _submit() {
    final err = _validate(_controller.text);
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: const ValueKey('music_playlist_name_input'),
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          labelText: 'Playlist name',
          errorText: _error,
        ),
        textInputAction: TextInputAction.done,
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('music_playlist_name_submit'),
          onPressed: _submit,
          child: Text(widget.submitLabel),
        ),
      ],
    );
  }
}
