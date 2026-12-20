import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The strip over a section in a [QuarkSettingsHub]'s narrow layout: a back
/// button to the list, then the section's name.
///
/// Key prefixes: `settings_hub_back` on the button.
class SettingsHubBackBar extends StatelessWidget {
  /// Creates the strip for the section called [title].
  const SettingsHubBackBar({
    required this.title,
    required this.hubTitle,
    required this.onBack,
    super.key,
  });

  /// The name of the section on screen.
  final String title;

  /// The name of the list the button returns to, read out as
  /// "Back to [hubTitle]".
  final String hubTitle;

  /// Called when the back button is tapped.
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingXs,
          vertical: tokens.spacingXs,
        ),
        child: Row(
          children: [
            IconButton(
              key: const ValueKey('settings_hub_back'),
              icon: const Icon(QuarkIcons.arrow_back),
              tooltip: 'Back to $hubTitle',
              onPressed: onBack,
            ),
            SizedBox(width: tokens.spacingXs),
            Flexible(
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
