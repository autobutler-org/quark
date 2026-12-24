import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/models/smart_playlist.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens [SmartPlaylistEditorDialog], returning the saved smart playlist name
/// when created/updated or null when canceled (#3001).
Future<String?> showSmartPlaylistEditorDialog(
  BuildContext context, {
  SmartPlaylistDraft? initialDraft,
  bool isEditing = false,
  required Future<Object?> Function(String name, SmartPlaylistSpec spec) onSave,
  Future<SmartPlaylistPreview> Function(SmartPlaylistSpec spec)? onPreview,
  Duration previewDelay = const Duration(milliseconds: 300),
}) => showDialog<String>(
  context: context,
  builder: (dialogContext) => SmartPlaylistEditorDialog(
    initialDraft: initialDraft,
    isEditing: isEditing,
    onSave: onSave,
    onPreview: onPreview,
    previewDelay: previewDelay,
  ),
);

/// App dialog host connecting [SmartPlaylistEditor] to debounced live rule
/// previews and save callbacks, translating errors via [Errors.smartPlaylist].
class SmartPlaylistEditorDialog extends StatefulWidget {
  /// Creates a smart playlist editor dialog.
  const SmartPlaylistEditorDialog({
    required this.onSave,
    this.initialDraft,
    this.isEditing = false,
    this.onPreview,
    this.previewDelay = const Duration(milliseconds: 300),
    super.key,
  });

  /// Starting draft when editing or creating. Defaults to "Played in the last
  /// month".
  final SmartPlaylistDraft? initialDraft;

  /// True when editing an existing smart playlist.
  final bool isEditing;

  /// Persists the smart playlist, returning the thrown error or null on
  /// success.
  final Future<Object?> Function(String name, SmartPlaylistSpec spec) onSave;

  /// Evaluates live match counts for unsaved rules; defaults to
  /// [MusicService.previewSmartPlaylist].
  final Future<SmartPlaylistPreview> Function(SmartPlaylistSpec spec)?
  onPreview;

  /// Debounce delay before issuing a preview request after edits.
  final Duration previewDelay;

  @override
  State<SmartPlaylistEditorDialog> createState() =>
      _SmartPlaylistEditorDialogState();
}

class _SmartPlaylistEditorDialogState extends State<SmartPlaylistEditorDialog> {
  late SmartPlaylistDraft _draft =
      widget.initialDraft ?? defaultSmartPlaylistPresets.first.draft;
  Timer? _previewTimer;
  int _previewNonce = 0;
  int? _previewCount;
  bool _previewing = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _schedulePreview(immediate: true);
  }

  @override
  void dispose() {
    _previewTimer?.cancel();
    super.dispose();
  }

  void _onDraftChanged(SmartPlaylistDraft next) {
    setState(() {
      _draft = next;
      _error = null;
    });
    _schedulePreview();
  }

  void _schedulePreview({bool immediate = false}) {
    _previewTimer?.cancel();
    final delay = immediate ? Duration.zero : widget.previewDelay;
    _previewTimer = Timer(delay, _runPreview);
  }

  Future<void> _runPreview() async {
    final nonce = ++_previewNonce;
    if (mounted) {
      setState(() => _previewing = true);
    }
    try {
      final spec = SmartPlaylistSpec.fromDraft(_draft);
      final previewFn =
          widget.onPreview ??
          (s) => MusicService.previewSmartPlaylist(s, limit: 10);
      final res = await previewFn(spec);
      if (!mounted || nonce != _previewNonce) return;
      setState(() {
        _previewCount = res.total;
        _previewing = false;
      });
    } catch (_) {
      if (!mounted || nonce != _previewNonce) return;
      setState(() {
        _previewCount = null;
        _previewing = false;
      });
    }
  }

  Future<void> _save() async {
    final trimmedName = _draft.name.trim();
    if (trimmedName.isEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final spec = SmartPlaylistSpec.fromDraft(_draft);
    final error = await widget.onSave(trimmedName, spec);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _saving = false;
        _error = Errors.smartPlaylist(
          error,
          widget.isEditing
              ? 'update the smart playlist'
              : 'create the smart playlist',
        );
      });
      return;
    }
    Navigator.of(context).pop(trimmedName);
  }

  @override
  Widget build(BuildContext context) {
    return SmartPlaylistEditor(
      draft: _draft,
      isEditing: widget.isEditing,
      previewCount: _previewCount,
      isPreviewing: _previewing,
      isSaving: _saving,
      error: _error,
      onDraftChanged: _onDraftChanged,
      onSave: _save,
      onCancel: () => Navigator.of(context).pop(),
    );
  }
}
