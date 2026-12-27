import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/album_share_item.dart';
import '../../theme/quark_tokens.dart';

/// Form inside `AlbumShareSheet` for sharing an album with one household
/// member, defaulting to view-only ([AlbumShareRole.viewer]) with contributor
/// as an explicit choice (#1952).
class AlbumShareAddForm extends StatefulWidget {
  /// Creates the share form over available household [people].
  const AlbumShareAddForm({
    required this.people,
    required this.busyUserIds,
    required this.onShare,
    this.hasExistingShares = false,
    super.key,
  });

  /// Household accounts that do not yet have access to this album.
  final List<AlbumSharePerson> people;

  /// Account IDs with a change currently in flight.
  final Set<int> busyUserIds;

  /// Whether the album is already shared with someone, used for the empty-list
  /// hint when every household account already has access.
  final bool hasExistingShares;

  /// Called when the user submits a new share.
  final void Function(AlbumSharePerson person, AlbumShareRole role) onShare;

  @override
  State<AlbumShareAddForm> createState() => _AlbumShareAddFormState();
}

class _AlbumShareAddFormState extends State<AlbumShareAddForm> {
  int? _selectedUserId;
  AlbumShareRole _role = AlbumShareRole.viewer;

  AlbumSharePerson? get _selectedPerson {
    if (widget.people.isEmpty) return null;
    for (final person in widget.people) {
      if (person.id == _selectedUserId) return person;
    }
    return widget.people.first;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final selected = _selectedPerson;

    if (selected == null) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
        child: Text(
          widget.hasExistingShares
              ? 'Everyone in your household already has access to this album.'
              : 'There are no other household accounts to share with yet.',
          key: const ValueKey('album_share_no_more_people'),
          style: TextStyle(color: tokens.mutedForeground),
        ),
      );
    }

    final isBusy = widget.busyUserIds.contains(selected.id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Share with someone',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        InputDecorator(
          decoration: InputDecoration(
            labelText: 'Person',
            border: const OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(
              horizontal: tokens.spacingSm + tokens.spacingXs,
            ),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              mouseCursor: WidgetStateMouseCursor.clickable,
              dropdownMenuItemMouseCursor: WidgetStateMouseCursor.clickable,
              key: const ValueKey('album_share_person_picker'),
              value: selected.id,
              isExpanded: true,
              dropdownColor: tokens.card,
              borderRadius: BorderRadius.circular(tokens.radiusLg),
              items: [
                for (final person in widget.people)
                  DropdownMenuItem<int>(
                    key: ValueKey('album_share_person_${person.id}'),
                    value: person.id,
                    child: Text(
                      person.username,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: isBusy
                  ? null
                  : (id) => setState(() => _selectedUserId = id),
            ),
          ),
        ),
        SizedBox(height: tokens.spacingSm),
        Wrap(
          spacing: tokens.spacingXs,
          runSpacing: tokens.spacingXs,
          children: [
            for (final role in AlbumShareRole.values)
              ChoiceChip(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('album_share_role_choice_${role.apiValue}'),
                label: Text(role.label),
                selected: _role == role,
                onSelected: isBusy
                    ? null
                    : (picked) {
                        if (picked) setState(() => _role = role);
                      },
              ),
          ],
        ),
        SizedBox(height: tokens.spacingXs),
        Text(
          _role.description,
          key: const ValueKey('album_share_role_help'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: tokens.mutedForeground,
          ),
        ),
        SizedBox(height: tokens.spacingSm),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            key: const ValueKey('album_share_submit'),
            onPressed: isBusy
                ? null
                : () {
                    final role = _role;
                    setState(() {
                      _selectedUserId = null;
                      _role = AlbumShareRole.viewer;
                    });
                    widget.onShare(selected, role);
                  },
            icon: const Icon(QuarkIcons.share_outlined, size: 18),
            label: const Text('Share'),
          ),
        ),
      ],
    );
  }
}
