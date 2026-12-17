import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/photo_tag_item.dart';
import '../../theme/quark_tokens.dart';
import 'photo_tag_chip.dart';

/// The sheet body for tagging one photo or many: the tags they already carry,
/// and a field for adding one.
///
/// [tags] are every account's tags on the photos. The viewer's own come with
/// a remove button that calls [onRemove]; another account's are read-only and
/// name their owner (see `PhotoTagChip`). As the viewer types, the field
/// suggests from [suggestions], the viewer's own tags, matching anywhere in the
/// name and leaving out those already applied. It never suggests a name that
/// is not in [suggestions]. Choosing a suggestion, pressing Add, or submitting
/// the field calls [onAdd] with the name and clears the field; whether that
/// name is a new tag or an existing one is the caller's to work out.
///
/// The typed text is the only thing held here, in the field's controller.
/// Show it with `showQuarkSheet`, which gives it a height cap, scrolling,
/// and keyboard inset padding.
///
/// Key prefixes: `photo_tag_editor_field` on the field,
/// `photo_tag_editor_add` on its add button, `photo_tag_suggestion_<id>` on
/// each suggestion, `photo_tag_editor_empty` on the no-tags line,
/// `photo_tag_editor_error` on the error, and `PhotoTagChip`'s prefixes on the
/// applied tags.
///
/// ```dart
/// showQuarkSheet<void>(
///   context,
///   title: controller.selectedCount == 1
///       ? 'Tags'
///       : 'Tag ${controller.selectedCount} photos',
///   builder: (context) => ListenableBuilder(
///     listenable: controller,
///     builder: (context, _) => PhotoTagEditor(
///       photoCount: controller.selectedCount,
///       tags: controller.tagsOnSelection,
///       suggestions: controller.myTags,
///       error: controller.tagError,
///       onAdd: controller.addTag,
///       onRemove: controller.removeTag,
///     ),
///   ),
/// );
/// ```
class PhotoTagEditor extends StatefulWidget {
  /// Creates the editor for [photoCount] items carrying [tags].
  const PhotoTagEditor({
    required this.photoCount,
    required this.tags,
    required this.suggestions,
    required this.onAdd,
    required this.onRemove,
    this.pluralItemLabel = 'photos',
    this.error,
    super.key,
  });

  /// How many items are being tagged. More than one says so in the title.
  final int photoCount;

  /// Plural noun shown in the heading when [photoCount] is greater than 1
  /// (for example `'photos'` or `'items'`).
  final String pluralItemLabel;

  /// Every account's tags on the photos, in the order they are shown.
  final List<PhotoTagItem> tags;

  /// The viewer's own tags, the only names the field suggests.
  final List<PhotoTagItem> suggestions;

  /// Called with the trimmed name to apply to the photos.
  final ValueChanged<String> onAdd;

  /// Called with one of the viewer's own [tags] whose remove button was
  /// tapped.
  final ValueChanged<PhotoTagItem> onRemove;

  /// A user-facing message for an add or remove that failed, or null.
  final String? error;

  /// The most suggestions listed at once, so a long tag list does not push
  /// the field off a phone's screen.
  static const int maxSuggestions = 8;

  @override
  State<PhotoTagEditor> createState() => _PhotoTagEditorState();
}

class _PhotoTagEditorState extends State<PhotoTagEditor> {
  final TextEditingController _field = TextEditingController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _add(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    widget.onAdd(trimmed);
    _field.clear();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final error = widget.error;
    final applied = {
      for (final tag in widget.tags)
        if (tag.isOwn) tag.id,
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.photoCount == 1
              ? 'Tags'
              : 'Tag ${widget.photoCount} ${widget.pluralItemLabel}',
          style: theme.textTheme.titleMedium,
        ),
        SizedBox(height: tokens.spacingSm),
        if (widget.tags.isEmpty)
          Text(
            'No tags yet.',
            key: const ValueKey('photo_tag_editor_empty'),
            style: TextStyle(color: tokens.mutedForeground),
          )
        else
          Wrap(
            spacing: tokens.spacingXs,
            runSpacing: tokens.spacingXs,
            children: [
              for (final tag in widget.tags)
                PhotoTagChip(tag: tag, onRemove: () => widget.onRemove(tag)),
            ],
          ),
        if (error != null) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            error,
            key: const ValueKey('photo_tag_editor_error'),
            style: TextStyle(color: tokens.error),
          ),
        ],
        SizedBox(height: tokens.spacingMd),
        ListenableBuilder(
          listenable: _field,
          builder: (context, _) {
            final query = _field.text.trim().toLowerCase();
            final matches = query.isEmpty
                ? const <PhotoTagItem>[]
                : widget.suggestions
                      .where(
                        (tag) =>
                            tag.isOwn &&
                            !applied.contains(tag.id) &&
                            tag.name.toLowerCase().contains(query),
                      )
                      .take(PhotoTagEditor.maxSuggestions)
                      .toList();

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const ValueKey('photo_tag_editor_field'),
                  controller: _field,
                  textInputAction: TextInputAction.done,
                  onSubmitted: _add,
                  decoration: InputDecoration(
                    hintText: 'Add a tag',
                    prefixIcon: const Icon(QuarkIcons.photo_tag),
                    suffixIcon: IconButton(
                      key: const ValueKey('photo_tag_editor_add'),
                      tooltip: 'Add tag',
                      icon: const Icon(QuarkIcons.add),
                      onPressed: query.isEmpty ? null : () => _add(_field.text),
                    ),
                  ),
                ),
                for (final tag in matches)
                  ListTile(
                    key: ValueKey('photo_tag_suggestion_${tag.id}'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(QuarkIcons.photo_tag, size: 18),
                    title: Text(tag.name, overflow: TextOverflow.ellipsis),
                    onTap: () => _add(tag.name),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
