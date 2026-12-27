import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/smart_playlist_models.dart';
import '../theme/quark_tokens.dart';
import 'smart_playlist_rule_row.dart';

/// Plain-language editor for creating or editing a smart playlist (#3001).
///
/// The widget is purely presentational: the caller owns [draft],
/// [previewCount], [isPreviewing], [isSaving], and [error], and handles
/// [onDraftChanged], [onSave], and [onCancel]. Quick starter chips populate
/// common plain-English mixes ("Played in the last month", "Favorites",
/// "Recently added", "Forgotten favorites", "Never played").
///
/// Key prefixes: `smart_playlist_editor` on the root container,
/// `smart_playlist_name_input` on the name field,
/// `smart_playlist_preset_<id>` on starter chips,
/// `smart_playlist_match_mode` on the all/any selector,
/// `smart_playlist_add_rule` on "+ Add rule",
/// `smart_playlist_plain_summary` on the live plain-English summary,
/// `smart_playlist_sort_field` and `smart_playlist_sort_order` on sort
/// controls, `smart_playlist_limit_tracks` on the song cap input,
/// `smart_playlist_preview_count` on the live match count,
/// `smart_playlist_cancel`, and `smart_playlist_save`.
///
/// ```dart
/// SmartPlaylistEditor(
///   draft: draft,
///   previewCount: 42,
///   onDraftChanged: setDraft,
///   onSave: saveSmartPlaylist,
///   onCancel: closeDialog,
/// );
/// ```
class SmartPlaylistEditor extends StatefulWidget {
  /// Creates a smart playlist rule editor bound to [draft].
  const SmartPlaylistEditor({
    required this.draft,
    required this.onDraftChanged,
    required this.onSave,
    required this.onCancel,
    this.isEditing = false,
    this.presets = defaultSmartPlaylistPresets,
    this.previewCount,
    this.isPreviewing = false,
    this.isSaving = false,
    this.error,
    super.key,
  });

  /// Current editable smart playlist draft.
  final SmartPlaylistDraft draft;

  /// True when editing an existing smart playlist (hides starter presets).
  final bool isEditing;

  /// Starter presets offered when creating a new smart playlist.
  final List<SmartPlaylistPreset> presets;

  /// Live count of matching songs returned by the preview endpoint, or null.
  final int? previewCount;

  /// True while a live preview count request is in flight.
  final bool isPreviewing;

  /// True while saving the smart playlist.
  final bool isSaving;

  /// Optional plain-language error sentence composed by the app.
  final String? error;

  /// Called with the updated draft whenever any field changes.
  final ValueChanged<SmartPlaylistDraft> onDraftChanged;

  /// Called when the user taps Save.
  final VoidCallback onSave;

  /// Called when the user taps Cancel.
  final VoidCallback onCancel;

  @override
  State<SmartPlaylistEditor> createState() => _SmartPlaylistEditorState();
}

class _SmartPlaylistEditorState extends State<SmartPlaylistEditor> {
  late final TextEditingController _nameController = TextEditingController(
    text: widget.draft.name,
  );
  late final TextEditingController _limitController = TextEditingController(
    text: '${widget.draft.trackLimit}',
  );

  @override
  void didUpdateWidget(covariant SmartPlaylistEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.draft.name != _nameController.text) {
      _nameController.value = TextEditingValue(
        text: widget.draft.name,
        selection: TextSelection.collapsed(offset: widget.draft.name.length),
      );
    }
    final nextLimit = '${widget.draft.trackLimit}';
    if (nextLimit != _limitController.text &&
        oldWidget.draft.trackLimit != widget.draft.trackLimit) {
      _limitController.value = TextEditingValue(
        text: nextLimit,
        selection: TextSelection.collapsed(offset: nextLimit.length),
      );
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _limitController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final draft = widget.draft;
    final isSaving = widget.isSaving;
    final canSave = !isSaving && draft.name.trim().isNotEmpty;

    return AlertDialog(
      key: const ValueKey('smart_playlist_editor'),
      title: Text(
        widget.isEditing ? 'Edit smart playlist' : 'New smart playlist',
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!widget.isEditing && widget.presets.isNotEmpty) ...[
                Text(
                  'Quick starters',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
                SizedBox(height: tokens.spacingXs),
                Wrap(
                  spacing: tokens.spacingXs,
                  runSpacing: tokens.spacingXs,
                  children: [
                    for (final preset in widget.presets)
                      ActionChip(
                        mouseCursor: WidgetStateMouseCursor.clickable,
                        key: ValueKey('smart_playlist_preset_${preset.id}'),
                        label: Text(preset.label),
                        onPressed: isSaving
                            ? null
                            : () => widget.onDraftChanged(preset.draft),
                      ),
                  ],
                ),
                SizedBox(height: tokens.spacingMd),
              ],
              TextField(
                key: const ValueKey('smart_playlist_name_input'),
                controller: _nameController,
                enabled: !isSaving,
                decoration: const InputDecoration(
                  labelText: 'Playlist name',
                  hintText: 'Songs I played in the last month',
                ),
                onChanged: (next) =>
                    widget.onDraftChanged(draft.copyWith(name: next)),
              ),
              SizedBox(height: tokens.spacingMd),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingXs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Include songs that match',
                    style: theme.textTheme.bodyMedium,
                  ),
                  SizedBox(
                    width: 108,
                    child: DropdownButtonFormField<SmartPlaylistMatchMode>(
                      mouseCursor: WidgetStateMouseCursor.clickable,
                      dropdownMenuItemMouseCursor:
                          WidgetStateMouseCursor.clickable,
                      key: const ValueKey('smart_playlist_match_mode'),
                      initialValue: draft.matchMode,
                      isExpanded: true,
                      decoration: const InputDecoration(isDense: true),
                      items: [
                        for (final mode in SmartPlaylistMatchMode.values)
                          DropdownMenuItem(
                            value: mode,
                            child: Text(mode.label),
                          ),
                      ],
                      onChanged: isSaving
                          ? null
                          : (next) {
                              if (next != null) {
                                widget.onDraftChanged(
                                  draft.copyWith(matchMode: next),
                                );
                              }
                            },
                    ),
                  ),
                  Text('of these rules:', style: theme.textTheme.bodyMedium),
                ],
              ),
              SizedBox(height: tokens.spacingSm),
              for (var i = 0; i < draft.rules.length; i++) ...[
                SmartPlaylistRuleRow(
                  index: i,
                  rule: draft.rules[i],
                  disabled: isSaving,
                  onChanged: (updated) {
                    final next = List<SmartPlaylistRuleDraft>.of(draft.rules);
                    next[i] = updated;
                    widget.onDraftChanged(draft.copyWith(rules: next));
                  },
                  onRemove: draft.rules.length <= 1
                      ? null
                      : () {
                          final next = List<SmartPlaylistRuleDraft>.of(
                            draft.rules,
                          )..removeAt(i);
                          widget.onDraftChanged(draft.copyWith(rules: next));
                        },
                ),
                SizedBox(height: tokens.spacingSm),
              ],
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const ValueKey('smart_playlist_add_rule'),
                  onPressed: isSaving || draft.rules.length >= 20
                      ? null
                      : () {
                          final next =
                              List<SmartPlaylistRuleDraft>.of(draft.rules)..add(
                                const SmartPlaylistRuleDraft(
                                  field: SmartPlaylistField.genre,
                                  op: SmartPlaylistOperator.isEqual,
                                  value: 'Jazz',
                                ),
                              );
                          widget.onDraftChanged(draft.copyWith(rules: next));
                        },
                  icon: const Icon(QuarkIcons.add, size: 18),
                  label: const Text('Add rule'),
                ),
              ),
              SizedBox(height: tokens.spacingMd),
              Container(
                key: const ValueKey('smart_playlist_plain_summary'),
                padding: EdgeInsets.all(tokens.spacingSm),
                decoration: BoxDecoration(
                  color: tokens.card,
                  border: Border.all(color: tokens.border),
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                ),
                child: Text(
                  draft.plainSummary,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.foreground,
                  ),
                ),
              ),
              SizedBox(height: tokens.spacingMd),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 180,
                    child: DropdownButtonFormField<SmartPlaylistSortField>(
                      mouseCursor: WidgetStateMouseCursor.clickable,
                      dropdownMenuItemMouseCursor:
                          WidgetStateMouseCursor.clickable,
                      key: const ValueKey('smart_playlist_sort_field'),
                      initialValue: draft.sortField,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Sort by',
                        isDense: true,
                      ),
                      items: [
                        for (final f in SmartPlaylistSortField.values)
                          DropdownMenuItem(value: f, child: Text(f.label)),
                      ],
                      onChanged: isSaving
                          ? null
                          : (next) {
                              if (next == null) return;
                              widget.onDraftChanged(
                                draft.copyWith(
                                  sortField: next,
                                  sortOrder: next.defaultOrder,
                                ),
                              );
                            },
                    ),
                  ),
                  if (draft.sortField != SmartPlaylistSortField.random)
                    SizedBox(
                      width: 144,
                      child: DropdownButtonFormField<SmartPlaylistSortOrder>(
                        mouseCursor: WidgetStateMouseCursor.clickable,
                        dropdownMenuItemMouseCursor:
                            WidgetStateMouseCursor.clickable,
                        key: const ValueKey('smart_playlist_sort_order'),
                        initialValue: draft.sortOrder,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Order',
                          isDense: true,
                        ),
                        items: [
                          for (final o in SmartPlaylistSortOrder.values)
                            DropdownMenuItem(value: o, child: Text(o.label)),
                        ],
                        onChanged: isSaving
                            ? null
                            : (next) {
                                if (next != null) {
                                  widget.onDraftChanged(
                                    draft.copyWith(sortOrder: next),
                                  );
                                }
                              },
                      ),
                    ),
                  SizedBox(
                    width: 128,
                    child: TextField(
                      key: const ValueKey('smart_playlist_limit_tracks'),
                      controller: _limitController,
                      enabled: !isSaving,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Limit songs',
                        isDense: true,
                      ),
                      onChanged: (raw) {
                        final parsed = int.tryParse(raw.trim());
                        if (parsed != null && parsed >= 1 && parsed <= 10000) {
                          widget.onDraftChanged(
                            draft.copyWith(trackLimit: parsed),
                          );
                        }
                      },
                    ),
                  ),
                ],
              ),
              SizedBox(height: tokens.spacingMd),
              Row(
                children: [
                  if (widget.isPreviewing) ...[
                    const QuarkLoader(size: 16),
                    SizedBox(width: tokens.spacingXs),
                    Text(
                      'Checking library…',
                      key: const ValueKey('smart_playlist_preview_count'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.mutedForeground,
                      ),
                    ),
                  ] else if (widget.previewCount != null)
                    Text(
                      widget.previewCount == 1
                          ? 'Matches 1 song'
                          : 'Matches ${widget.previewCount} songs',
                      key: const ValueKey('smart_playlist_preview_count'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.mutedForeground,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                ],
              ),
              if (widget.error != null && widget.error!.isNotEmpty) ...[
                SizedBox(height: tokens.spacingSm),
                Text(
                  widget.error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('smart_playlist_cancel'),
          onPressed: isSaving ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('smart_playlist_save'),
          onPressed: canSave ? widget.onSave : null,
          child: isSaving ? const QuarkLoader(size: 16) : const Text('Save'),
        ),
      ],
    );
  }
}
