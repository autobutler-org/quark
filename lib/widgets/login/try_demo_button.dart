import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// The sign-in page's way into demo mode (#5668), with a line saying what it
/// is, for someone who has no Quark yet or is reviewing the app.
///
/// Key: `login_try_demo`.
class TryDemoButton extends StatelessWidget {
  /// Creates the button; null [onPressed] disables it.
  const TryDemoButton({required this.onPressed, super.key});

  /// Starts the demo.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 32),
        OutlinedButton.icon(
          key: const ValueKey('login_try_demo'),
          onPressed: onPressed,
          icon: const Icon(QuarkIcons.visibility),
          label: const Text('Try demo'),
        ),
        const SizedBox(height: 8),
        Text(
          'No Quark yet? Look around with sample photos, files, music, and '
          'calendar events. Works offline.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
