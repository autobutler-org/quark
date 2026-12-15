import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// Where signing in a screen from a phone stands. See [DisplaySignInPrompt].
enum DisplaySignInStatus {
  /// Asking whether to sign the screen in.
  ready,

  /// The approval is on its way to the Quark.
  approving,

  /// The screen is signed in.
  done,

  /// The approval failed; the prompt shows the error it was given.
  failed,
}

/// The phone's side of signing in a screen, such as a photo frame, by
/// scanning the QR code it shows (#3435): what the screen will be able to do,
/// a button to sign it in, and then that it worked.
///
/// The screen gets a view-only sign-in of the phone's account, so the copy
/// says plainly that it shows photos, the person's own calendar events
/// (#4719) and what they are playing (#4720), that it can play, pause and
/// skip what they are playing (#4730), and nothing else. When several people
/// may use one screen ([shared], #3438), it also says that anyone in front of
/// the screen can show this person's albums and calendar and control what
/// they play. Every state is an input: the
/// page decides when to approve and composes the [error] sentence.
///
/// With [unlock] it is the phone's side of unlocking a screen that is already
/// signed in (#4722): the screen asks before it changes album or signs out, so
/// the copy says that is what someone in front of it wants to do.
///
/// Key prefixes: `display_sign_in_approve`, `display_sign_in_cancel` and
/// `display_sign_in_done` on the buttons.
///
/// ```dart
/// DisplaySignInPrompt(
///   status: controller.status,
///   shared: controller.shared,
///   error: controller.error == null
///       ? null
///       : Errors.message(controller.error, 'sign in the screen'),
///   onApprove: controller.approve,
///   onCancel: () => context.go(AppRoutes.files),
///   onDone: () => context.go(AppRoutes.files),
/// );
/// ```
class DisplaySignInPrompt extends StatelessWidget {
  /// Creates the prompt in [status].
  const DisplaySignInPrompt({
    required this.status,
    required this.onApprove,
    required this.onCancel,
    required this.onDone,
    this.error,
    this.shared = false,
    this.unlock = false,
    super.key,
  });

  /// Which step to show.
  final DisplaySignInStatus status;

  /// Whether several people may use one screen, each signing it in from
  /// their own phone. The prompt then says that others may be on it too and
  /// that anyone in front of it can show this person's albums and calendar
  /// and control what they play.
  final bool shared;

  /// Whether the screen asks to be unlocked, to change its album or sign
  /// out, rather than to be signed in.
  final bool unlock;

  /// The sentence to show when [status] is [DisplaySignInStatus.failed],
  /// written by the app.
  final String? error;

  /// Signs the screen in, or unlocks it. Called from the main button while
  /// [status] is [DisplaySignInStatus.ready].
  final VoidCallback onApprove;

  /// Leaves without signing the screen in, from **Not now** or, after a
  /// failure, **Close**.
  final VoidCallback onCancel;

  /// Leaves after the screen is signed in.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final approving = status == DisplaySignInStatus.approving;
    return switch (status) {
      DisplaySignInStatus.ready ||
      DisplaySignInStatus.approving => EmptyStateWidget(
        icon: QuarkIcons.photo_library,
        headline: unlock ? 'Unlock the screen?' : 'Sign in the screen?',
        subtext: unlock
            ? 'Someone at the screen wants to choose another album or sign '
                  'it out. Say yes only if that’s you or someone you trust.'
            : 'The screen will be able to show your photo albums and your own '
                  'calendar events, and see what you’re playing and control '
                  'it: play, pause or skip to the next song. It can’t open '
                  'your other files or change anything else.'
                  '${shared ? ' Other people can sign this screen in too, and '
                            'anyone in front of it can show your albums and '
                            'calendar and control what you’re playing.' : ''}',
        action: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              key: const ValueKey('display_sign_in_approve'),
              onPressed: approving ? null : onApprove,
              child: approving
                  ? const QuarkLoader(size: 20)
                  : Text(unlock ? 'Unlock the screen' : 'Sign in the screen'),
            ),
            SizedBox(height: tokens.spacingSm),
            TextButton(
              key: const ValueKey('display_sign_in_cancel'),
              onPressed: approving ? null : onCancel,
              child: const Text('Not now'),
            ),
          ],
        ),
      ),
      DisplaySignInStatus.done => EmptyStateWidget(
        icon: QuarkIcons.check_circle_outline,
        headline: unlock ? 'The screen is unlocked' : 'The screen is signed in',
        subtext: unlock
            ? 'You can put your phone away. The screen now lets you choose '
                  'an album or sign it out.'
            : 'You can put your phone away. To sign the screen out, tap the '
                  'picture on it, choose Sign out, and scan the square it '
                  'shows with this phone.',
        action: FilledButton(
          key: const ValueKey('display_sign_in_done'),
          onPressed: onDone,
          child: const Text('Done'),
        ),
      ),
      DisplaySignInStatus.failed => EmptyStateWidget(
        icon: QuarkIcons.error_outline,
        headline: unlock
            ? 'The screen isn’t unlocked'
            : 'The screen isn’t signed in',
        subtext: error,
        action: FilledButton(
          key: const ValueKey('display_sign_in_cancel'),
          onPressed: onCancel,
          child: const Text('Close'),
        ),
      ),
    };
  }
}
