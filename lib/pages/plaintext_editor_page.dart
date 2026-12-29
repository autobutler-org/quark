import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';
import 'package:quark/widgets/plaintext_editor/plaintext_editor_body.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A simple plaintext editor for text-like files (txt, md, json, yaml, etc.)
class PlaintextEditorPage extends StatefulWidget {
  final String filePath;
  final String deviceSerial;

  const PlaintextEditorPage({
    required this.filePath,
    this.deviceSerial = '',
    super.key,
  });

  @override
  State<PlaintextEditorPage> createState() => _PlaintextEditorPageState();
}

class _PlaintextEditorPageState extends State<PlaintextEditorPage> {
  final TextEditingController _textController = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;

  /// The thrown object, not its message — the render decides whether it means
  /// "your Quark is unreachable" or "the request failed" (#1637).
  Object? _error;

  late String _displayName;

  @override
  void initState() {
    super.initState();
    _displayName = widget.filePath.split('/').last;
    _textController.addListener(_onTextChanged);
    _loadFile();
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (!_dirty && mounted) {
      setState(() => _dirty = true);
    }
  }

  Future<void> _loadFile() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final serial = serialOrNull(widget.deviceSerial);
      final bytes = await FilesService.downloadFileBytes(
        widget.filePath,
        serial: serial,
      );
      if (!mounted) return;
      final text = bytes != null && bytes.isNotEmpty
          ? utf8.decode(bytes, allowMalformed: true)
          : '';
      _textController.removeListener(_onTextChanged);
      _textController.text = text;
      _textController.addListener(_onTextChanged);
      setState(() {
        _loading = false;
        _dirty = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  /// Saves unsaved edits, for an action that reads the stored file. False when
  /// they could not be, which [_saveFile] reports.
  Future<bool> _storeEdits() async {
    if (_dirty) await _saveFile();
    return mounted && !_dirty;
  }

  Future<void> _saveFile() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final bytes = utf8.encode(_textController.text);
      final fileName = _displayName;
      final parentDir = parentPath(widget.filePath);
      final serial = serialOrNull(widget.deviceSerial);
      await FilesService.uploadBytes(
        parentDir,
        fileName,
        bytes,
        serial: serial,
        overwrite: true,
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _dirty = false;
      });
      showMessage(context, 'Saved');
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showMessage(context, Errors.message(e, 'save the file'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final embedded = EmbeddedFilePaneScope.maybeOf(context);
    return FileRouteChrome(
      filePath: widget.filePath,
      deviceSerial: widget.deviceSerial,
      dirty: _dirty,
      beforeSharing: _storeEdits,
      actions: [
        if (embedded?.onClosePlaintextEdit != null)
          QuarkBarChip(
            key: const ValueKey('plaintext_editor_done'),
            icon: QuarkIcons.visibility,
            label: 'Preview',
            onPressed: embedded!.onClosePlaintextEdit,
          ),
        QuarkBarChip(
          key: const ValueKey('plaintext_editor_save'),
          icon: QuarkIcons.save,
          label: _saving ? 'Saving...' : 'Save',
          onPressed: _dirty && !_saving ? _saveFile : null,
        ),
      ],
      body: PlaintextEditorBody(
        loading: _loading,
        error: _error,
        onRetry: _loadFile,
        controller: _textController,
        spellCheck: isProseFile(widget.filePath),
      ),
    );
  }
}
