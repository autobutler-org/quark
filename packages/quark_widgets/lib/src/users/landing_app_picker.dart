import 'package:material_ui/material_ui.dart';

import '../core/quark_dropdown_field.dart';
import '../models/grantable_app.dart';
import '../theme/quark_tokens.dart';

/// Dropdown picking which granted app an account opens on after signing in
/// (#4120): **Automatic** (default) plus every app in [availableApps] in
/// canonical order.
///
/// Passing null for [selected] selects **Automatic**, which resolves to the
/// first granted app in [GrantableApp.values] (or Settings when no apps are
/// enabled). When [showUnavailableSelection] is true and [selected] is not in
/// [availableApps], a disabled `<Label> (not available)` entry is shown so the
/// field reflects the stored preference without crashing while still letting
/// the user switch to **Automatic** or another granted app.
///
/// Key prefixes: none of its own; pass [fieldKey] to place a test key on the
/// underlying [QuarkDropdownField].
///
/// ```dart
/// LandingAppPicker(
///   availableApps: const {GrantableApp.files, GrantableApp.chat},
///   selected: selectedApp,
///   onChanged: (app) => setState(() => selectedApp = app),
/// );
/// ```
class LandingAppPicker extends StatelessWidget {
  /// Creates a picker offering [availableApps] and showing [selected].
  const LandingAppPicker({
    required this.availableApps,
    required this.selected,
    this.onChanged,
    this.labelText = 'Opens on',
    this.helperText,
    this.showUnavailableSelection = false,
    this.fieldKey,
    super.key,
  });

  /// Sentinel item value used when no specific app is chosen.
  static const String automatic = 'automatic';

  /// Apps the account currently has access to, listed after Automatic.
  final Set<GrantableApp> availableApps;

  /// Chosen opening app, or null for Automatic.
  final GrantableApp? selected;

  /// Called when the user selects Automatic (`null`) or an app. Null disables
  /// the dropdown.
  final ValueChanged<GrantableApp?>? onChanged;

  /// Floating label shown on the field, or null when a card heading labels it.
  final String? labelText;

  /// Optional explanation shown beneath the dropdown.
  final String? helperText;

  /// Whether to keep showing a disabled item when [selected] is not currently
  /// in [availableApps] (such as a saved preference whose app was revoked).
  final bool showUnavailableSelection;

  /// Optional key attached to the [QuarkDropdownField].
  final Key? fieldKey;

  /// First app in canonical [GrantableApp.values] order present in [apps], or
  /// null when [apps] is empty.
  static GrantableApp? automaticAppFor(Set<GrantableApp> apps) {
    for (final app in GrantableApp.values) {
      if (apps.contains(app)) return app;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final chosen = selected;
    final isUnavailable = chosen != null && !availableApps.contains(chosen);
    final showUnavailable = isUnavailable && showUnavailableSelection;
    final effectiveValue = chosen != null && (!isUnavailable || showUnavailable)
        ? chosen.id
        : automatic;
    final canChange =
        onChanged != null && (availableApps.isNotEmpty || showUnavailable);

    final items = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: automatic, child: Text('Automatic')),
      for (final app in GrantableApp.values)
        if (availableApps.contains(app))
          DropdownMenuItem(value: app.id, child: Text(app.label)),
      if (showUnavailable)
        DropdownMenuItem(
          value: chosen.id,
          enabled: false,
          child: Text('${chosen.label} (not available)'),
        ),
    ];

    final helper = helperText;
    final dropdown = KeyedSubtree(
      // DropdownButtonFormField keeps its own FormFieldState across builds and
      // misses programmatic initialValue or enabled/items transitions unless
      // keyed on those state inputs.
      key: ValueKey((effectiveValue, showUnavailable, canChange)),
      child: QuarkDropdownField<String>(
        key: fieldKey,
        initialValue: effectiveValue,
        labelText: labelText,
        items: items,
        onChanged: !canChange
            ? null
            : (id) {
                if (id == null) return;
                onChanged!(id == automatic ? null : GrantableApp.byId(id));
              },
      ),
    );

    if (helper == null) return dropdown;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        dropdown,
        SizedBox(height: tokens.spacingXs),
        Text(
          helper,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
        ),
      ],
    );
  }
}
