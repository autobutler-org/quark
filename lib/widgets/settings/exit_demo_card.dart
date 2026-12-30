import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The card at the top of Settings while the app is in demo mode (#5668): it
/// says the content is sample data, and tapping it ends the demo.
///
/// Key: `settings_exit_demo`.
class ExitDemoCard extends StatelessWidget {
  /// Creates the card, which calls [onExit] when tapped.
  const ExitDemoCard({required this.onExit, super.key});

  /// Ends the demo and leaves for sign-in.
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: QuarkTokens.of(context).spacingMd,
      ),
      child: SettingsRow(
        key: const ValueKey('settings_exit_demo'),
        leading: const Icon(QuarkIcons.logout),
        title: const Text('Exit demo'),
        subtitle: const Text(
          "You're looking at sample data. Exit to use your own Quark.",
        ),
        onTap: onExit,
      ),
    ),
  );
}
