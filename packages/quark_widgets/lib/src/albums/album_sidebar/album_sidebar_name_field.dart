import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Names an album in place: focused, with the name it has selected, so typing
/// replaces it.
///
/// Enter keeps what was typed, and so does clicking away. Escape, or leaving
/// it blank or with a [problem], keeps the name it had.
///
/// Key prefixes: `album_sidebar_name` on the field.
class AlbumSidebarNameField extends StatefulWidget {
  /// Creates a field starting from [name].
  const AlbumSidebarNameField({
    required this.name,
    required this.onDone,
    this.problem,
    super.key,
  });

  /// The name the album has.
  final String name;

  /// Called once, with the trimmed name to keep.
  final ValueChanged<String> onDone;

  /// Why the album cannot have a name, or null when it can.
  final String? Function(String name)? problem;

  @override
  State<AlbumSidebarNameField> createState() => _AlbumSidebarNameFieldState();
}

class _AlbumSidebarNameFieldState extends State<AlbumSidebarNameField> {
  late final _text = TextEditingController(
    text: widget.name,
  )..selection = TextSelection(baseOffset: 0, extentOffset: widget.name.length);
  final _focus = FocusNode();
  bool _done = false;

  String get _name => _text.text.trim();

  String? get _problem => _name.isEmpty || _name == widget.name
      ? null
      : widget.problem?.call(_name);

  @override
  void initState() {
    super.initState();
    _focus.addListener(_focusChanged);
  }

  @override
  void dispose() {
    _focus
      ..removeListener(_focusChanged)
      ..dispose();
    _text.dispose();
    super.dispose();
  }

  void _focusChanged() {
    if (!_focus.hasFocus) _finish(_problem == null ? _name : '');
  }

  void _submit() {
    if (_problem == null) return _finish(_name);
    _focus.requestFocus();
  }

  void _finish(String name) {
    if (_done) return;
    _done = true;
    widget.onDone(name.isEmpty ? widget.name : name);
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): () => _finish(''),
    },
    child: TextField(
      key: const ValueKey('album_sidebar_name'),
      controller: _text,
      focusNode: _focus,
      autofocus: true,
      style: const TextStyle(fontSize: 13),
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(
        isDense: true,
        labelText: 'Album name',
        errorText: _problem,
        errorMaxLines: 3,
      ),
      onChanged: (_) => setState(() {}),
      onEditingComplete: _submit,
    ),
  );
}
