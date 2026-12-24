import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/album_share_item.dart';
import '../theme/quark_tokens.dart';
import 'album_share_sheet/album_share_add_form.dart';
import 'album_share_sheet/album_share_row.dart';

/// Share dialog body for a photo album (#1952): explains clearly that everyone
/// the album is shared with sees every photo in it, lets the owner pick a
/// household member with view-only as the default and contributor as an
/// explicit choice, and lists current recipients with role controls and a Stop
/// sharing button.
///
/// Holds no domain state: [shares], [people], [busyUserIds], [isLoading], and
/// [error] flow in, and [onShare] and [onRevoke] flow out.
///
/// Key prefixes: `album_share_notice` on the plain visibility notice,
/// `album_share_person_picker` and `album_share_person_<userId>` on the person
/// dropdown, `album_share_role_choice_<role>` and `album_share_role_help` on
/// the role choices, `album_share_submit` on the Share button,
/// `album_share_no_more_people` when nobody else can be added,
/// `album_share_empty` when nobody has access yet, and
/// `album_share_row_<userId>`, `album_share_role_<userId>`,
/// `album_share_role_<userId>_<role>`, and `album_share_revoke_<userId>` on
/// each recipient row.
///
/// ```dart
/// AlbumShareSheet(
///   shares: controller.shares,
///   people: controller.availablePeople,
///   busyUserIds: controller.busyUserIds,
///   onShare: (person, role) => controller.share(person.id, role),
///   onRevoke: (entry) => controller.revoke(entry.userId),
/// );
/// ```
class AlbumShareSheet extends StatelessWidget {
  /// Creates the album share sheet.
  const AlbumShareSheet({
    required this.shares,
    required this.people,
    required this.onShare,
    required this.onRevoke,
    this.busyUserIds = const {},
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// Everyone the album is currently shared with.
  final List<AlbumShareEntry> shares;

  /// Household accounts the album can still be shared with.
  final List<AlbumSharePerson> people;

  /// Called when the owner shares the album with [person] or changes a
  /// recipient's [role].
  final void Function(AlbumSharePerson person, AlbumShareRole role) onShare;

  /// Called when the owner stops sharing the album with [entry].
  final ValueChanged<AlbumShareEntry> onRevoke;

  /// Account IDs with a share or revoke request in flight.
  final Set<int> busyUserIds;

  /// Whether the share list is loading. Shows a `QuarkLoader`.
  final bool isLoading;

  /// A user-facing error message composed by the app, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final heading = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w600,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const ValueKey('album_share_notice'),
          padding: EdgeInsets.all(tokens.spacingSm),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(tokens.radiusMd),
          ),
          child: Text(
            'People you share this album with will see every photo in it.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        SizedBox(height: tokens.spacingMd),
        if (error != null) ...[
          Text(error, style: TextStyle(color: tokens.error)),
          SizedBox(height: tokens.spacingSm),
        ],
        if (isLoading)
          Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: const Center(child: QuarkLoader()),
          )
        else ...[
          AlbumShareAddForm(
            people: people,
            busyUserIds: busyUserIds,
            hasExistingShares: shares.isNotEmpty,
            onShare: onShare,
          ),
          SizedBox(height: tokens.spacingMd),
          Text('Shared with', style: heading),
          SizedBox(height: tokens.spacingXs),
          if (shares.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
              child: Text(
                'Not shared with anyone yet.',
                key: const ValueKey('album_share_empty'),
                style: TextStyle(color: tokens.mutedForeground),
              ),
            )
          else
            for (final entry in shares)
              AlbumShareRow(
                entry: entry,
                isBusy: busyUserIds.contains(entry.userId),
                onChangeRole: (role) => onShare(
                  AlbumSharePerson(id: entry.userId, username: entry.username),
                  role,
                ),
                onRevoke: () => onRevoke(entry),
              ),
        ],
      ],
    );
  }
}
