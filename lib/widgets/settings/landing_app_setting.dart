import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The card on Settings → Account letting an account pick which of its granted
/// apps Quark opens on after signing in (#4120).
///
/// The caller owns [selected], [availableApps], and persistence; this renders
/// the card heading, [LandingAppPicker], optional loading indicator, and error
/// text.
///
/// Key: `settings_landing_app` on the underlying dropdown.
class LandingAppSetting extends StatelessWidget {
  /// Creates the opening-app settings card.
  const LandingAppSetting({
    required this.availableApps,
    required this.selected,
    required this.onChanged,
    this.isBusy = false,
    this.error,
    super.key,
  });

  /// Grantable apps this account currently holds.
  final Set<GrantableApp> availableApps;

  /// App chosen by the account, or null for Automatic.
  final GrantableApp? selected;

  /// Called when the user picks Automatic (`null`) or an app.
  final ValueChanged<GrantableApp?> onChanged;

  /// Whether a save request is in flight.
  final bool isBusy;

  /// Failure copy composed with `Errors.message`, or null.
  final String? error;

  String _helperText() {
    final chosen = selected;
    final automatic = LandingAppPicker.automaticAppFor(availableApps);
    if (chosen != null && !availableApps.contains(chosen)) {
      return automatic == null
          ? "${chosen.label} isn't available on your account right now, "
                'so Quark opens on Settings.'
          : "${chosen.label} isn't available on your account right now, "
                'so Quark opens on ${automatic.label}.';
    }
    if (availableApps.isEmpty) {
      return 'Quark opens on Settings when no apps are enabled.';
    }
    if (chosen == null) {
      return 'Automatic opens ${automatic!.label} when you sign in.';
    }
    return 'Opens ${chosen.label} when you sign in. Direct links still open '
        'where they point.';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final currentError = error;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Quark opens on',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (isBusy) const QuarkLoader(size: 20),
              ],
            ),
            const SizedBox(height: 12),
            LandingAppPicker(
              availableApps: availableApps,
              selected: selected,
              labelText: null,
              fieldKey: const ValueKey('settings_landing_app'),
              showUnavailableSelection: true,
              helperText: _helperText(),
              onChanged: isBusy ? null : onChanged,
            ),
            if (currentError != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(currentError, style: TextStyle(color: tokens.error)),
            ],
          ],
        ),
      ),
    );
  }
}
