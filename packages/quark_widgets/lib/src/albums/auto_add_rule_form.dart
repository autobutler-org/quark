import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/auto_add_rule_value.dart';
import '../theme/quark_tokens.dart';
import 'collection_rules_form/collection_day_button.dart';

/// An album's auto-add rule, as a form: the range of days a photo was taken
/// in, the folders or drives it comes from, the owner's tags it carries, and
/// a switch that pauses the rule. The rule reads where a file is, when it was
/// taken and the tags its owner typed, never what the picture shows.
///
/// It edits nothing itself. Every change comes back through [onChanged] as a
/// new [AutoAddRuleValue], and the caller hands the next one in. Adding a
/// folder is the caller's too, through [onAddFolder], since choosing one
/// means browsing the Quark. The tags to pick from are the caller's too, in
/// [availableTags]; a tag the rule names that is not among them still shows,
/// picked, so it can be taken off. When loading those tags failed, [tagsError]
/// is shown under the tags section instead of saying the account has no tags
/// yet. [error] is a sentence the caller composed, shown at the bottom. It is
/// only the form: the caller puts it in a dialog or a sheet, inside a scroll
/// view.
///
/// Key prefixes: `auto_add_from` and `auto_add_to` on the range's buttons
/// (each with `_clear`), `auto_add_folder_<index>` on each folder,
/// `auto_add_add_folder`, `auto_add_tag_<name>` on each tag, and
/// `auto_add_paused` on the switch.
///
/// ```dart
/// AutoAddRuleForm(
///   value: rule,
///   onChanged: (next) => setState(() => rule = next),
///   onAddFolder: pickFolder,
///   availableTags: const ['Garden', 'Summer'],
/// );
/// ```
class AutoAddRuleForm extends StatelessWidget {
  /// Creates the form over [value].
  const AutoAddRuleForm({
    required this.value,
    required this.onChanged,
    this.onAddFolder,
    this.availableTags = const [],
    this.tagsError,
    this.error,
    super.key,
  });

  /// The rule as it stands.
  final AutoAddRuleValue value;

  /// Called with the rule after every change.
  final ValueChanged<AutoAddRuleValue> onChanged;

  /// Asks for a folder to add; the caller adds it to [value] and hands it
  /// back. Null leaves "Add folder or drive" out.
  final VoidCallback? onAddFolder;

  /// Names of the owner's tags to choose from, in the order shown.
  final List<String> availableTags;

  /// Why [availableTags] could not be loaded, or null.
  final String? tagsError;

  /// The caller's sentence about the rule, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final gap = SizedBox(height: tokens.spacingMd);
    final heading = Theme.of(context).textTheme.titleSmall;
    final tagsError = this.tagsError;
    final error = this.error;
    final picked = {for (final tag in value.tags) tag.toLowerCase()};
    final shown = [
      ...availableTags,
      for (final tag in value.tags)
        if (!availableTags.any((t) => t.toLowerCase() == tag.toLowerCase()))
          tag,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Taken', style: heading),
        SizedBox(height: tokens.spacingSm),
        CollectionDayButton(
          keyPrefix: 'auto_add_from',
          label: 'From',
          day: value.from,
          onChanged: (day) => onChanged(value.withFrom(day)),
        ),
        SizedBox(height: tokens.spacingSm),
        CollectionDayButton(
          keyPrefix: 'auto_add_to',
          label: 'To',
          day: value.to,
          onChanged: (day) => onChanged(value.withTo(day)),
        ),
        gap,
        Text('From these folders or drives', style: heading),
        if (value.folders.isEmpty)
          Padding(
            padding: EdgeInsets.only(top: tokens.spacingSm),
            child: Text(
              'Any folder you can open.',
              style: TextStyle(color: tokens.mutedForeground),
            ),
          ),
        for (final (index, folder) in value.folders.indexed)
          ListTile(
            key: ValueKey('auto_add_folder_$index'),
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
              key: const ValueKey('auto_add_add_folder'),
              onPressed: onAddFolder,
              icon: const Icon(QuarkIcons.add),
              label: const Text('Add folder or drive'),
            ),
          ),
        gap,
        Text('With any of your tags', style: heading),
        SizedBox(height: tokens.spacingSm),
        if (tagsError != null) ...[
          Text(tagsError, style: TextStyle(color: tokens.error)),
          if (shown.isNotEmpty) SizedBox(height: tokens.spacingSm),
        ] else if (shown.isEmpty)
          Text(
            'You have no tags yet.',
            style: TextStyle(color: tokens.mutedForeground),
          ),
        if (shown.isNotEmpty)
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              for (final tag in shown)
                FilterChip(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('auto_add_tag_$tag'),
                  avatar: const Icon(QuarkIcons.photo_tag, size: 16),
                  label: Text(tag, overflow: TextOverflow.ellipsis),
                  selected: picked.contains(tag.toLowerCase()),
                  showCheckmark: false,
                  onSelected: (on) => onChanged(
                    value.copyWith(
                      tags: on
                          ? [...value.tags, tag]
                          : [
                              for (final t in value.tags)
                                if (t.toLowerCase() != tag.toLowerCase()) t,
                            ],
                    ),
                  ),
                ),
            ],
          ),
        gap,
        SwitchListTile(
          key: const ValueKey('auto_add_paused'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Paused'),
          subtitle: const Text('Keep the rule, but add no new photos'),
          value: value.paused,
          onChanged: (on) => onChanged(value.copyWith(paused: on)),
        ),
        if (error != null) ...[
          gap,
          Text(error, style: TextStyle(color: tokens.error)),
        ],
      ],
    );
  }
}
