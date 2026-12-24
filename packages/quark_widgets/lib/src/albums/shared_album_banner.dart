import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// Calm header line shown above a shared album's photo grid, naming who
/// shared the album and whether the viewer can add photos (#1952).
///
/// Key prefixes: `shared_album_banner` on the banner container.
///
/// ```dart
/// SharedAlbumBanner(
///   sharedBy: 'alice',
///   canAddPhotos: false,
/// );
/// ```
class SharedAlbumBanner extends StatelessWidget {
  /// Creates a banner for a shared album owned by [sharedBy].
  const SharedAlbumBanner({
    required this.sharedBy,
    this.canAddPhotos = false,
    super.key,
  });

  /// Username of the person who shared the album.
  final String sharedBy;

  /// Whether the signed-in member has contributor permission.
  final bool canAddPhotos;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final accessLabel = canAddPhotos ? 'Can add photos' : 'View only';
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        tokens.spacingSm,
        tokens.spacingMd,
        tokens.spacingXs,
      ),
      child: Container(
        key: const ValueKey('shared_album_banner'),
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingSm + tokens.spacingXs,
          vertical: tokens.spacingSm,
        ),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(tokens.radiusMd),
        ),
        child: Row(
          children: [
            Icon(
              QuarkIcons.group_outlined,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            SizedBox(width: tokens.spacingSm),
            Expanded(
              child: Text(
                'Shared by $sharedBy · $accessLabel',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
