import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';

/// Where connecting a phone from a QR code stands. See [ConnectQuarkStatus].
enum ConnectQuarkStep {
  /// Finding the Quark and signing in.
  connecting,

  /// The Quark is saved, but the code did not sign the phone in: the person
  /// signs in with their password.
  signIn,

  /// The Quark could not be saved, as when no address in the code answered.
  failed,
}

/// The phone's side of connecting to a Quark by scanning the QR code a
/// signed-in browser shows (#2345): that it is connecting, and, when the code
/// could not sign the phone in, why and what to do next.
///
/// Signing in successfully has no step here: the app moves on to the Quark.
/// Every state is an input; [error] is a sentence the app wrote.
///
/// Key prefixes: `connect_quark_sign_in` and `connect_quark_close` on the
/// buttons.
///
/// ```dart
/// ConnectQuarkStatus(
///   step: controller.step,
///   quarkName: controller.quarkName,
///   error: controller.error == null
///       ? null
///       : Errors.message(controller.error, 'connect to your Quark'),
///   onSignIn: () => context.go(AppRoutes.login),
///   onClose: () => context.go(AppRoutes.login),
/// );
/// ```
class ConnectQuarkStatus extends StatelessWidget {
  /// Creates the view at [step].
  const ConnectQuarkStatus({
    required this.step,
    required this.onSignIn,
    required this.onClose,
    this.quarkName,
    this.error,
    super.key,
  });

  /// Which step to show.
  final ConnectQuarkStep step;

  /// The name of the Quark being connected, when the code named one.
  final String? quarkName;

  /// Why the phone is not signed in, or why the Quark could not be saved;
  /// written by the app.
  final String? error;

  /// Goes to sign in with a password, at [ConnectQuarkStep.signIn].
  final VoidCallback onSignIn;

  /// Leaves after a failure, at [ConnectQuarkStep.failed].
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final quark = quarkName == null ? 'your Quark' : quarkName!;
    return switch (step) {
      ConnectQuarkStep.connecting => EmptyStateWidget(
        icon: QuarkIcons.smartphone,
        headline: 'Connecting to $quark',
        subtext: 'Keep this phone on the same Wi-Fi as your Quark.',
        action: const QuarkLoader(size: 32),
      ),
      ConnectQuarkStep.signIn => EmptyStateWidget(
        icon: QuarkIcons.lock_outline,
        headline: '$quark is saved',
        subtext: error ?? 'Sign in to finish connecting.',
        action: FilledButton(
          key: const ValueKey('connect_quark_sign_in'),
          onPressed: onSignIn,
          child: const Text('Sign in'),
        ),
      ),
      ConnectQuarkStep.failed => EmptyStateWidget(
        icon: QuarkIcons.error_outline,
        headline: 'Couldn’t connect',
        subtext: error,
        action: FilledButton(
          key: const ValueKey('connect_quark_close'),
          onPressed: onClose,
          child: const Text('Close'),
        ),
      ),
    };
  }
}
