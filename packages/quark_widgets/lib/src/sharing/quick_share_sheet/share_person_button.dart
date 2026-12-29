import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_avatar.dart';
import '../../core/quark_loader.dart';
import '../../models/principal_item.dart';
import '../../theme/quark_tokens.dart';

/// One face in a [QuickShareSheet]: an account's avatar or a group's icon over
/// its name, with a check once it [hasAccess] and progress while [isBusy].
///
/// A part of [QuickShareSheet], tested through it.
///
/// Key prefix: `quick_share_<kind>_<id>`.
class SharePersonButton extends StatelessWidget {
  /// Creates the button for [principal].
  const SharePersonButton({
    required this.principal,
    required this.onTap,
    this.hasAccess = false,
    this.isBusy = false,
    super.key,
  });

  /// The width of one face, name included.
  static const double width = 76;

  /// The diameter of the circle.
  static const double avatarSize = 52;

  /// Who the button shares with.
  final PrincipalItem principal;

  /// Whether they can already open the item.
  final bool hasAccess;

  /// Whether a change for them is in flight, which ignores taps.
  final bool isBusy;

  /// Runs on a tap.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final name = principal.name;
    return Semantics(
      button: true,
      label: hasAccess ? '$name, has access' : 'Share with $name',
      excludeSemantics: true,
      onTap: isBusy ? null : onTap,
      child: InkWell(
        key: ValueKey('quick_share_${principal.keySuffix}'),
        mouseCursor: WidgetStateMouseCursor.clickable,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        onTap: isBusy ? null : onTap,
        child: SizedBox(
          width: width,
          child: Padding(
            padding: EdgeInsets.symmetric(
              vertical: tokens.spacingSm,
              horizontal: tokens.spacingXs,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: tokens.spacingXs,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (principal.kind == PrincipalKind.user)
                      QuarkAvatar(
                        id: '${principal.id}',
                        name: name,
                        size: avatarSize,
                      )
                    else
                      CircleAvatar(
                        radius: avatarSize / 2,
                        backgroundColor: tokens.input,
                        foregroundColor: tokens.secondaryForeground,
                        child: const Icon(QuarkIcons.group_outlined),
                      ),
                    if (hasAccess || isBusy)
                      PositionedDirectional(
                        end: -4,
                        bottom: -4,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: tokens.card,
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: isBusy
                                ? const QuarkLoader(size: 18)
                                : Icon(
                                    QuarkIcons.check_circle_outline,
                                    size: 18,
                                    color: tokens.primary,
                                  ),
                          ),
                        ),
                      ),
                  ],
                ),
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
