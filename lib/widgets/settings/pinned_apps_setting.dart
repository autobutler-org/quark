import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The card on Settings → Account letting an account pin granted apps to the
/// top of the drawer and reorder them (#4662).
///
/// The caller owns [availableApps], [pinnedApps], [landingApp], and
/// persistence; this renders the card heading, helper text, [PinnedAppsPicker],
/// optional loading indicator, and error text.
///
/// Key prefixes: `settings_pinned_apps_<appId>`,
/// `settings_pinned_apps_item_<appId>`, `settings_pinned_apps_up_<appId>`, and
/// `settings_pinned_apps_down_<appId>` on the underlying picker.
class PinnedAppsSetting extends StatelessWidget {
  /// Creates the pinned-apps settings card.
  const PinnedAppsSetting({
    required this.availableApps,
    required this.pinnedApps,
    required this.onChanged,
    this.landingApp,
    this.isBusy = false,
    this.error,
    super.key,
  });

  /// Grantable apps this account currently holds.
  final Set<GrantableApp> availableApps;

  /// Ordered apps currently pinned by the account.
  final List<GrantableApp> pinnedApps;

  /// Chosen opening app, or null for Automatic.
  final GrantableApp? landingApp;

  /// Called when the user pins, unpins, or reorders apps.
  final ValueChanged<List<GrantableApp>> onChanged;

  /// Whether a save request is in flight.
  final bool isBusy;

  /// Failure copy composed with `Errors.message`, or null.
  final String? error;

  String _helperText(bool hasPins) {
    if (availableApps.isEmpty) {
      return 'No apps are currently enabled on your account.';
    }
    if (!hasPins) {
      return 'Pin apps to keep them at the top of the drawer. Everything else '
          'moves under More apps.';
    }
    final chosen = landingApp;
    final effectiveLanding = chosen != null && availableApps.contains(chosen)
        ? chosen
        : LandingAppPicker.automaticAppFor(availableApps);
    if (effectiveLanding == null || pinnedApps.contains(effectiveLanding)) {
      return 'Pinned apps appear at the top of the drawer in this order.';
    }
    return 'Pinned apps appear at the top of the drawer in this order, after '
        '${effectiveLanding.label}.';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final currentError = error;
    final hasPins = pinnedApps.any(availableApps.contains);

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
                    'Pinned apps',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (isBusy) const QuarkLoader(size: 20),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _helperText(hasPins),
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
            if (availableApps.isNotEmpty) ...[
              const SizedBox(height: 8),
              PinnedAppsPicker(
                availableApps: availableApps,
                pinnedApps: pinnedApps,
                keyPrefix: 'settings_pinned_apps',
                onChanged: isBusy ? null : onChanged,
              ),
            ],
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
