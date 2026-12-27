import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/album_share_item.dart';
import '../../theme/quark_tokens.dart';

/// One household member row inside `AlbumShareSheet`, with a role picker and
/// a Stop sharing button (#1952).
class AlbumShareRow extends StatelessWidget {
  /// Creates a row for [entry].
  const AlbumShareRow({
    required this.entry,
    required this.isBusy,
    required this.onChangeRole,
    required this.onRevoke,
    super.key,
  });

  /// The household member and their current role.
  final AlbumShareEntry entry;

  /// Whether a change for this person is currently in flight.
  final bool isBusy;

  /// Called when the owner switches this person's role.
  final ValueChanged<AlbumShareRole> onChangeRole;

  /// Called when the owner taps Stop sharing.
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Padding(
      key: ValueKey('album_share_row_${entry.userId}'),
      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                QuarkIcons.person_outline,
                size: 20,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Text(
                  entry.username,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (isBusy)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: QuarkLoader(size: 18),
                ),
            ],
          ),
          if (!isBusy)
            Wrap(
              spacing: tokens.spacingXs,
              runSpacing: tokens.spacingXs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                PopupMenuButton<AlbumShareRole>(
                  key: ValueKey('album_share_role_${entry.userId}'),
                  tooltip: 'Change access for ${entry.username}',
                  onSelected: onChangeRole,
                  itemBuilder: (context) => [
                    for (final role in AlbumShareRole.values)
                      PopupMenuItem<AlbumShareRole>(
                        key: ValueKey(
                          'album_share_role_${entry.userId}_${role.apiValue}',
                        ),
                        value: role,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              role.label,
                              style: TextStyle(
                                fontWeight: role == entry.role
                                    ? FontWeight.w600
                                    : FontWeight.normal,
                              ),
                            ),
                            Text(
                              role.description,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: tokens.mutedForeground,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: kMinInteractiveDimension,
                        minHeight: kMinInteractiveDimension,
                      ),
                      child: Center(
                        widthFactor: 1,
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: tokens.spacingXs,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                entry.role.label,
                                style: theme.textTheme.labelMedium,
                              ),
                              const Icon(QuarkIcons.arrow_drop_down, size: 18),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                TextButton(
                  key: ValueKey('album_share_revoke_${entry.userId}'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(
                      kMinInteractiveDimension,
                      kMinInteractiveDimension,
                    ),
                  ),
                  onPressed: onRevoke,
                  child: const Text('Stop sharing'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
