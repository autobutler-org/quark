import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/users/user_avatar.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Profile card at the top of Settings → Account (#2419, #5516): the
/// signed-in user's picture, username, optional role label, picture controls,
/// and a prominent **Sign out** action right on the card.
///
/// Keys: `settings_profile_pick`, `settings_profile_remove`,
/// `settings_profile_sign_out`, and the avatar's `avatar_<userId>`.
class SettingsProfileCard extends StatelessWidget {
  /// Creates the card.
  const SettingsProfileCard({
    required this.userId,
    required this.username,
    required this.avatarVersion,
    required this.isBusy,
    required this.error,
    required this.onPick,
    required this.onRemove,
    this.roleLabel,
    this.onSignOut,
    super.key,
  });

  /// The signed-in account's id, or null until the Quark has said.
  final int? userId;

  /// The signed-in username, shown on the card and drawn as initials without a
  /// picture.
  final String username;

  /// Optional role line under [username], such as `Admin` or `Member`.
  final String? roleLabel;

  /// The picture's version, or null when there is none.
  final int? avatarVersion;

  /// Whether an upload or removal is under way; the buttons wait for it.
  final bool isBusy;

  /// Why the last change failed, from `Errors.avatar`, or null.
  final String? error;

  /// Called when the user taps Choose picture.
  final VoidCallback onPick;

  /// Called when the user taps Remove.
  final VoidCallback onRemove;

  /// Called when the user taps Sign out. Null hides the Sign out button.
  final VoidCallback? onSignOut;

  @override
  Widget build(BuildContext context) {
    final id = userId;
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final displayName = username.trim().isEmpty ? 'Profile' : username;
    final role = roleLabel?.trim();
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (id != null)
                  UserAvatar(
                    userId: id,
                    name: username,
                    version: avatarVersion,
                    size: 64,
                  )
                else
                  QuarkAvatar(id: username, name: username, size: 64),
                SizedBox(width: tokens.spacingMd),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        displayName,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (role != null && role.isNotEmpty)
                        Text(
                          role,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: tokens.mutedForeground,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: tokens.spacingMd),
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  key: const ValueKey('settings_profile_pick'),
                  onPressed: isBusy || id == null ? null : onPick,
                  icon: const Icon(QuarkIcons.image_outlined),
                  label: const Text('Choose picture'),
                ),
                if (avatarVersion != null)
                  TextButton(
                    key: const ValueKey('settings_profile_remove'),
                    onPressed: isBusy ? null : onRemove,
                    child: const Text('Remove'),
                  ),
                if (onSignOut != null)
                  OutlinedButton.icon(
                    key: const ValueKey('settings_profile_sign_out'),
                    onPressed: onSignOut,
                    icon: const Icon(QuarkIcons.logout),
                    label: const Text('Sign out'),
                  ),
                if (isBusy) const QuarkLoader(size: 20),
              ],
            ),
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ],
        ),
      ),
    );
  }
}
