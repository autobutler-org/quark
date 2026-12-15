import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feature_flag.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A switch per beta feature flag (#2542), for admins only. It was Settings'
/// Features tab; it is now a section of Quark admin's Maintenance tab (#4152).
///
/// The tab shows it only while the Quark has betas, and owns the flags and
/// which are being saved; this renders them and reports a flip. It does not
/// scroll on its own: the tab's list does.
class BetaFeaturesList extends StatelessWidget {
  /// Creates the list.
  const BetaFeaturesList({
    required this.flags,
    required this.isSaving,
    required this.onChanged,
    super.key,
  });

  /// Every flag in the Quark's registry.
  final List<FeatureFlag> flags;

  /// Whether a change to the flag with this key is being saved. Holds its
  /// switch still.
  final bool Function(String key) isSaving;

  /// Called with a flag's key and the value an admin picked.
  final void Function(String key, bool enabled) onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < flags.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          FeatureFlagTile(
            flagKey: flags[i].key,
            label: flags[i].label,
            description: flags[i].description,
            enabled: flags[i].enabled,
            isBusy: isSaving(flags[i].key),
            onChanged: (enabled) => onChanged(flags[i].key, enabled),
          ),
        ],
      ],
    );
  }
}
