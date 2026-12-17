import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/music_tag_edit.dart';
import '../theme/quark_tokens.dart';

/// A modal form for editing embedded audio metadata tags on one track or across
/// an entire album (#4370).
///
/// The form opens pre-filled with [initial]. For multi-track edits, any field
/// listed in [MusicTagValues.mixed] shows a "Mixed" placeholder and is omitted
/// from the [MusicTagPatch] delivered to [onSave] unless the user edits it.
///
/// The dialog does not close itself. While the caller saves the tags it passes
/// [isSubmitting], and any error message composed by the caller comes back via
/// [error].
///
/// Key prefixes: `music_tag_editor_dialog`, `music_tag_field_title`,
/// `music_tag_field_artist`, `music_tag_field_album_artist`,
/// `music_tag_field_album`, `music_tag_field_genre`, `music_tag_field_track_no`,
/// `music_tag_field_disc_no`, `music_tag_field_year`,
/// `music_tag_editor_cancel`, and `music_tag_editor_save`.
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => MusicTagEditorDialog(
///     initial: currentTags,
///     isSubmitting: controller.saving,
///     error: saveError,
///     onSave: savePatch,
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class MusicTagEditorDialog extends StatefulWidget {
  /// Creates an audio tag editor dialog pre-filled with [initial].
  const MusicTagEditorDialog({
    required this.initial,
    required this.onSave,
    required this.onCancel,
    this.title = 'Edit info',
    this.subtitle,
    this.isSubmitting = false,
    this.error,
    super.key,
  });

  /// Heading shown at the top of the dialog.
  final String title;

  /// Optional context line under the heading, such as the file name or track count.
  final String? subtitle;

  /// Current embedded tags (and any mixed fields for multi-track edits).
  final MusicTagValues initial;

  /// Whether a save is currently in flight. Disables controls and shows a loader.
  final bool isSubmitting;

  /// User-facing error sentence composed by the caller, shown above the actions.
  final String? error;

  /// Called with only the fields the user modified once every field validates.
  final ValueChanged<MusicTagPatch> onSave;

  /// Called when the user dismisses the dialog via Cancel.
  final VoidCallback onCancel;

  @override
  State<MusicTagEditorDialog> createState() => _MusicTagEditorDialogState();
}

class _MusicTagEditorDialogState extends State<MusicTagEditorDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _titleController;
  late final TextEditingController _artistController;
  late final TextEditingController _albumArtistController;
  late final TextEditingController _albumController;
  late final TextEditingController _genreController;
  late final TextEditingController _trackNoController;
  late final TextEditingController _discNoController;
  late final TextEditingController _yearController;

  // Tracks which mixed fields the user explicitly interacted with, so an
  // untouched mixed field is never included in the saved patch.
  final Set<MusicTagField> _editedMixed = {};

  @override
  void initState() {
    super.initState();
    final v = widget.initial;
    _titleController = TextEditingController(
      text: v.mixed.contains(MusicTagField.title) ? '' : v.title,
    );
    _artistController = TextEditingController(
      text: v.mixed.contains(MusicTagField.artist) ? '' : v.artist,
    );
    _albumArtistController = TextEditingController(
      text: v.mixed.contains(MusicTagField.albumArtist) ? '' : v.albumArtist,
    );
    _albumController = TextEditingController(
      text: v.mixed.contains(MusicTagField.album) ? '' : v.album,
    );
    _genreController = TextEditingController(
      text: v.mixed.contains(MusicTagField.genre) ? '' : v.genre,
    );
    _trackNoController = TextEditingController(
      text: v.mixed.contains(MusicTagField.trackNo) || v.trackNo == null
          ? ''
          : '${v.trackNo}',
    );
    _discNoController = TextEditingController(
      text: v.mixed.contains(MusicTagField.discNo) || v.discNo == null
          ? ''
          : '${v.discNo}',
    );
    _yearController = TextEditingController(
      text: v.mixed.contains(MusicTagField.year) || v.year == null
          ? ''
          : '${v.year}',
    );
  }

  @override
  void dispose() {
    _titleController.dispose();
    _artistController.dispose();
    _albumArtistController.dispose();
    _albumController.dispose();
    _genreController.dispose();
    _trackNoController.dispose();
    _discNoController.dispose();
    _yearController.dispose();
    super.dispose();
  }

  void _onFieldChanged(MusicTagField field) {
    setState(() {
      if (widget.initial.mixed.contains(field)) {
        _editedMixed.add(field);
      }
    });
  }

  String? _validateText(String? value) {
    final text = (value ?? '').trim();
    if (text.length > 1024) return 'Must be at most 1024 characters';
    return null;
  }

  String? _validateCount(String? value) {
    final text = (value ?? '').trim();
    if (text.isEmpty) return null;
    final parsed = int.tryParse(text);
    if (parsed == null || parsed < 1 || parsed > 9999) {
      return '1–9999';
    }
    return null;
  }

  String? _validateYear(String? value) {
    final text = (value ?? '').trim();
    if (text.isEmpty) return null;
    final parsed = int.tryParse(text);
    if (parsed == null || parsed < 1 || parsed > 9999) {
      return '1–9999';
    }
    return null;
  }

  String? _diffString(
    MusicTagField field,
    TextEditingController controller,
    String initialValue,
  ) {
    final trimmed = controller.text.trim();
    if (widget.initial.mixed.contains(field)) {
      return _editedMixed.contains(field) ? trimmed : null;
    }
    return trimmed == initialValue.trim() ? null : trimmed;
  }

  int? _diffInt(
    MusicTagField field,
    TextEditingController controller,
    int? initialValue,
  ) {
    final trimmed = controller.text.trim();
    final parsed = trimmed.isEmpty ? 0 : (int.tryParse(trimmed) ?? 0);
    if (widget.initial.mixed.contains(field)) {
      return _editedMixed.contains(field) ? parsed : null;
    }
    final base = initialValue ?? 0;
    return parsed == base ? null : parsed;
  }

  MusicTagPatch _buildPatch() {
    final v = widget.initial;
    return MusicTagPatch(
      title: _diffString(MusicTagField.title, _titleController, v.title),
      artist: _diffString(MusicTagField.artist, _artistController, v.artist),
      albumArtist: _diffString(
        MusicTagField.albumArtist,
        _albumArtistController,
        v.albumArtist,
      ),
      album: _diffString(MusicTagField.album, _albumController, v.album),
      genre: _diffString(MusicTagField.genre, _genreController, v.genre),
      trackNo: _diffInt(MusicTagField.trackNo, _trackNoController, v.trackNo),
      discNo: _diffInt(MusicTagField.discNo, _discNoController, v.discNo),
      year: _diffInt(MusicTagField.year, _yearController, v.year),
    );
  }

  void _submit() {
    if (widget.isSubmitting) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final patch = _buildPatch();
    if (patch.isEmpty) return;
    widget.onSave(patch);
  }

  InputDecoration _decoration(String label, MusicTagField field) {
    final isMixed =
        widget.initial.mixed.contains(field) && !_editedMixed.contains(field);
    return InputDecoration(
      labelText: label,
      hintText: isMixed ? 'Mixed' : null,
      floatingLabelBehavior: isMixed
          ? FloatingLabelBehavior.always
          : FloatingLabelBehavior.auto,
      border: const OutlineInputBorder(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final subtitle = widget.subtitle;
    final error = widget.error;
    final hasChanges = !_buildPatch().isEmpty;

    return AlertDialog(
      key: const ValueKey('music_tag_editor_dialog'),
      title: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.title),
          if (subtitle != null && subtitle.isNotEmpty) ...[
            SizedBox(height: tokens.spacingXs),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
          ],
        ],
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  key: const ValueKey('music_tag_field_title'),
                  controller: _titleController,
                  enabled: !widget.isSubmitting,
                  decoration: _decoration('Title', MusicTagField.title),
                  textInputAction: TextInputAction.next,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validateText,
                  onChanged: (_) => _onFieldChanged(MusicTagField.title),
                ),
                SizedBox(height: tokens.spacingSm),
                TextFormField(
                  key: const ValueKey('music_tag_field_artist'),
                  controller: _artistController,
                  enabled: !widget.isSubmitting,
                  decoration: _decoration('Artist', MusicTagField.artist),
                  textInputAction: TextInputAction.next,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validateText,
                  onChanged: (_) => _onFieldChanged(MusicTagField.artist),
                ),
                SizedBox(height: tokens.spacingSm),
                TextFormField(
                  key: const ValueKey('music_tag_field_album_artist'),
                  controller: _albumArtistController,
                  enabled: !widget.isSubmitting,
                  decoration: _decoration(
                    'Album artist',
                    MusicTagField.albumArtist,
                  ),
                  textInputAction: TextInputAction.next,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validateText,
                  onChanged: (_) => _onFieldChanged(MusicTagField.albumArtist),
                ),
                SizedBox(height: tokens.spacingSm),
                TextFormField(
                  key: const ValueKey('music_tag_field_album'),
                  controller: _albumController,
                  enabled: !widget.isSubmitting,
                  decoration: _decoration('Album', MusicTagField.album),
                  textInputAction: TextInputAction.next,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validateText,
                  onChanged: (_) => _onFieldChanged(MusicTagField.album),
                ),
                SizedBox(height: tokens.spacingSm),
                TextFormField(
                  key: const ValueKey('music_tag_field_genre'),
                  controller: _genreController,
                  enabled: !widget.isSubmitting,
                  decoration: _decoration('Genre', MusicTagField.genre),
                  textInputAction: TextInputAction.next,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validateText,
                  onChanged: (_) => _onFieldChanged(MusicTagField.genre),
                ),
                SizedBox(height: tokens.spacingSm),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextFormField(
                        key: const ValueKey('music_tag_field_track_no'),
                        controller: _trackNoController,
                        enabled: !widget.isSubmitting,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(4),
                        ],
                        decoration: _decoration('Track', MusicTagField.trackNo),
                        textInputAction: TextInputAction.next,
                        autovalidateMode: AutovalidateMode.onUserInteraction,
                        validator: _validateCount,
                        onChanged: (_) =>
                            _onFieldChanged(MusicTagField.trackNo),
                      ),
                    ),
                    SizedBox(width: tokens.spacingSm),
                    Expanded(
                      child: TextFormField(
                        key: const ValueKey('music_tag_field_disc_no'),
                        controller: _discNoController,
                        enabled: !widget.isSubmitting,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(4),
                        ],
                        decoration: _decoration('Disc', MusicTagField.discNo),
                        textInputAction: TextInputAction.next,
                        autovalidateMode: AutovalidateMode.onUserInteraction,
                        validator: _validateCount,
                        onChanged: (_) => _onFieldChanged(MusicTagField.discNo),
                      ),
                    ),
                    SizedBox(width: tokens.spacingSm),
                    Expanded(
                      child: TextFormField(
                        key: const ValueKey('music_tag_field_year'),
                        controller: _yearController,
                        enabled: !widget.isSubmitting,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(4),
                        ],
                        decoration: _decoration('Year', MusicTagField.year),
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) => _submit(),
                        autovalidateMode: AutovalidateMode.onUserInteraction,
                        validator: _validateYear,
                        onChanged: (_) => _onFieldChanged(MusicTagField.year),
                      ),
                    ),
                  ],
                ),
                if (error != null) ...[
                  SizedBox(height: tokens.spacingSm),
                  Text(error, style: TextStyle(color: tokens.error)),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('music_tag_editor_cancel'),
          onPressed: widget.isSubmitting ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('music_tag_editor_save'),
          onPressed: widget.isSubmitting || !hasChanges ? null : _submit,
          child: widget.isSubmitting
              ? const QuarkLoader(size: 20)
              : const Text('Save'),
        ),
      ],
    );
  }
}
