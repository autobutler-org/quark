import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The "Publish to groups" part of the feed subscribe and edit dialogs, for
/// an admin (#5175): a heading, what picking groups means, and the package's
/// group picker over [groups], `everyone` first.
///
/// The selection is the caller's: [selectedIds] in, [onChanged] out with the
/// whole new set of group ids. Null [onChanged] disables it while a request is
/// in flight. Each group's option carries the picker's
/// `principal_option_group_<id>` key, and the explanation
/// `feed_publish_groups_help`.
///
/// ```dart
/// FeedPublishGroupsField(
///   groups: groups,
///   selectedIds: picked,
///   help: 'Leave empty to subscribe just yourself.',
///   onChanged: (ids) => setState(() => picked = ids),
/// )
/// ```
class FeedPublishGroupsField extends StatelessWidget {
  /// Creates the field over [groups].
  const FeedPublishGroupsField({
    required this.groups,
    required this.selectedIds,
    required this.help,
    this.onChanged,
    super.key,
  });

  /// The Quark's groups, in the order they are offered.
  final List<PrincipalItem> groups;

  /// Ids of the groups currently picked.
  final Set<int> selectedIds;

  /// One sentence on what an empty selection means here.
  final String help;

  /// Called with the whole new set of picked group ids. Null disables the
  /// picker.
  final ValueChanged<Set<int>>? onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onChanged = this.onChanged;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingXs,
      children: [
        Text(
          'Publish to groups',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: tokens.foreground,
          ),
        ),
        Text(
          'Everyone in a picked group sees this feed, with notifications off. '
          '$help',
          key: const ValueKey('feed_publish_groups_help'),
          style: TextStyle(color: tokens.mutedForeground),
        ),
        IgnorePointer(
          ignoring: onChanged == null,
          child: PrincipalPicker(
            options: groups,
            selection: {
              for (final group in groups)
                if (selectedIds.contains(group.id)) group,
            },
            searchLabel: 'Search groups',
            onSelected: (group) {
              if (onChanged == null) return;
              final next = {...selectedIds};
              if (!next.remove(group.id)) next.add(group.id);
              onChanged(Set.unmodifiable(next));
            },
          ),
        ),
      ],
    );
  }
}
