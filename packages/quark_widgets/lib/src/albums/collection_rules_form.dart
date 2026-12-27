import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_segmented_choice.dart';
import '../models/collection_rules_value.dart';
import '../models/photo_tag_item.dart';
import '../theme/quark_tokens.dart';
import 'collection_rules_form/collection_day_button.dart';
import 'collection_rules_form/collection_dimensions_fields.dart';
import 'collection_rules_form/collection_list_field.dart';
import 'review_window_picker.dart';

/// The rules of a rule-based collection, as a form: whether a photo has to
/// pass every rule or any one, a date range over the date taken or added,
/// folders, folder names, favorites only, the account's own tags, file types,
/// file-name patterns, a size and shape, and how long a photo that arrived on
/// its own (a phone backing up, a Google Photos import) stays. Every rule is
/// plain: it reads the file's name, type, place, dates, size, how it arrived
/// and the tags a person typed on it, never what the picture shows.
///
/// It edits nothing itself. Every change comes back through [onChanged] as a
/// new [CollectionRulesValue], and the caller hands the next one in. Adding a
/// folder is the caller's too, through [onAddFolder], since choosing one
/// means browsing the Quark. [tags] are the account's own tags to choose
/// from; a chosen id with no tag in [tags] stays in the value. [error] is a sentence the caller composed, shown
/// at the bottom. It is only the form: the caller puts it in a dialog or a
/// sheet, inside a scroll view.
///
/// Key prefixes: `collection_match_all` and `collection_match_any` on the
/// match choice, `collection_date_taken` and `collection_date_added` on the
/// date choice, `collection_date_from` and `collection_date_to` on the range's
/// buttons (each with `_clear`), `collection_folder_<index>` on each folder,
/// `collection_add_folder`, `collection_folder_names`, `collection_favorites`,
/// `collection_tags` on the tag chips, with `collection_tag_<id>` on each and
/// `collection_tags_empty` on the line shown when there are none,
/// `collection_file_types`, `collection_name_patterns`, and
/// `collection_dimensions_min_width`, `_max_width`, `_min_height`,
/// `_max_height` and `collection_dimensions_shape_<slug>` (with `any` and
/// `custom`) on the size and shape rule, and `review_window_<days>` and
/// `review_window_off` from [ReviewWindowPicker] on the arrival rule.
///
/// ```dart
/// CollectionRulesForm(
///   value: rules,
///   onChanged: (next) => setState(() => rules = next),
///   onAddFolder: pickFolder,
///   tags: tags.tagItems,
/// );
/// ```
class CollectionRulesForm extends StatelessWidget {
  /// Creates the form over [value].
  const CollectionRulesForm({
    required this.value,
    required this.onChanged,
    this.onAddFolder,
    this.tags = const [],
    this.error,
    super.key,
  });

  /// The rules as they stand.
  final CollectionRulesValue value;

  /// Called with the rules after every change.
  final ValueChanged<CollectionRulesValue> onChanged;

  /// Asks for a folder to add; the caller adds it to [value] and hands it
  /// back. Null leaves "Add folder" out.
  final VoidCallback? onAddFolder;

  /// The account's tags a photo can be chosen by. Another account's tag
  /// (one with an owner name) is left out, since only the account's own
  /// count.
  final List<PhotoTagItem> tags;

  /// The caller's sentence about the rules, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final gap = SizedBox(height: tokens.spacingMd);
    final heading = Theme.of(context).textTheme.titleSmall;
    final error = this.error;
    final ownTags = [
      for (final tag in tags)
        if (tag.isOwn) tag,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Photos that match', style: heading),
        SizedBox(height: tokens.spacingSm),
        QuarkSegmentedChoice<bool>(
          segments: const [
            ButtonSegment(
              value: false,
              label: Text('Every rule', key: ValueKey('collection_match_all')),
            ),
            ButtonSegment(
              value: true,
              label: Text('Any rule', key: ValueKey('collection_match_any')),
            ),
          ],
          selected: value.matchAny,
          onChanged: (any) => onChanged(value.copyWith(matchAny: any)),
        ),
        gap,
        Text('Dates', style: heading),
        SizedBox(height: tokens.spacingSm),
        QuarkSegmentedChoice<CollectionDateField>(
          segments: const [
            ButtonSegment(
              value: CollectionDateField.taken,
              label: Text('Date taken', key: ValueKey('collection_date_taken')),
            ),
            ButtonSegment(
              value: CollectionDateField.added,
              label: Text('Date added', key: ValueKey('collection_date_added')),
            ),
          ],
          selected: value.dateField,
          onChanged: (field) => onChanged(value.copyWith(dateField: field)),
        ),
        SizedBox(height: tokens.spacingSm),
        CollectionDayButton(
          keyPrefix: 'collection_date_from',
          label: 'From',
          day: value.from,
          onChanged: (day) => onChanged(value.withFrom(day)),
        ),
        SizedBox(height: tokens.spacingSm),
        CollectionDayButton(
          keyPrefix: 'collection_date_to',
          label: 'To',
          day: value.to,
          onChanged: (day) => onChanged(value.withTo(day)),
        ),
        gap,
        Text('Folders', style: heading),
        for (final (index, folder) in value.folders.indexed)
          ListTile(
            key: ValueKey('collection_folder_$index'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(QuarkIcons.folder),
            title: Text(folder.label),
            subtitle: folder.driveName.isEmpty ? null : Text(folder.driveName),
            trailing: IconButton(
              tooltip: 'Remove',
              icon: const Icon(QuarkIcons.close),
              onPressed: () => onChanged(
                value.copyWith(folders: [...value.folders]..removeAt(index)),
              ),
            ),
          ),
        if (onAddFolder != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('collection_add_folder'),
              onPressed: onAddFolder,
              icon: const Icon(QuarkIcons.add),
              label: const Text('Add folder'),
            ),
          ),
        SizedBox(height: tokens.spacingSm),
        CollectionListField(
          key: const ValueKey('collection_folder_names'),
          label: 'Folder names',
          helper: 'Folders with these names, anywhere: Screenshots, Scans',
          values: value.folderNames,
          onChanged: (names) => onChanged(value.copyWith(folderNames: names)),
        ),
        gap,
        SwitchListTile(
          key: const ValueKey('collection_favorites'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Only favorites'),
          value: value.favoritesOnly,
          onChanged: (on) => onChanged(value.copyWith(favoritesOnly: on)),
        ),
        gap,
        Text('Tags', style: heading),
        SizedBox(height: tokens.spacingSm),
        if (ownTags.isEmpty)
          Text(
            'No tags yet. Select photos and choose Tag to add one.',
            key: const ValueKey('collection_tags_empty'),
            style: TextStyle(color: tokens.mutedForeground),
          )
        else
          Wrap(
            key: const ValueKey('collection_tags'),
            spacing: tokens.spacingXs,
            runSpacing: tokens.spacingXs,
            children: [
              for (final tag in ownTags)
                FilterChip(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('collection_tag_${tag.id}'),
                  avatar: const Icon(QuarkIcons.photo_tag, size: 16),
                  label: Text(tag.name, overflow: TextOverflow.ellipsis),
                  selected: value.tagIds.contains(tag.id),
                  onSelected: (on) => onChanged(
                    value.copyWith(
                      tagIds: on
                          ? [...value.tagIds, tag.id]
                          : [
                              for (final id in value.tagIds)
                                if (id != tag.id) id,
                            ],
                    ),
                  ),
                ),
            ],
          ),
        gap,
        CollectionListField(
          key: const ValueKey('collection_file_types'),
          label: 'File types',
          helper: 'png, heic, mov',
          values: value.fileTypes,
          onChanged: (types) => onChanged(value.copyWith(fileTypes: types)),
        ),
        gap,
        CollectionListField(
          key: const ValueKey('collection_name_patterns'),
          label: 'File names',
          helper: 'Text in the name, or * for any text: Screenshot*',
          values: value.namePatterns,
          onChanged: (patterns) =>
              onChanged(value.copyWith(namePatterns: patterns)),
        ),
        gap,
        Text('Size and shape', style: heading),
        SizedBox(height: tokens.spacingSm),
        CollectionDimensionsFields(
          value: value.dimensions,
          onChanged: (dimensions) =>
              onChanged(value.copyWith(dimensions: dimensions)),
        ),
        gap,
        Text('Arrived on their own', style: heading),
        SizedBox(height: tokens.spacingXs),
        Text(
          'Photos your phone backed up or a Google Photos import brought in, '
          'for this long after they arrived',
          style: TextStyle(color: tokens.mutedForeground),
        ),
        SizedBox(height: tokens.spacingSm),
        ReviewWindowPicker(
          days: value.reviewDays,
          allowOff: true,
          onChanged: (days) => onChanged(value.withReviewDays(days)),
        ),
        if (error != null) ...[
          gap,
          Text(error, style: TextStyle(color: tokens.error)),
        ],
      ],
    );
  }
}
