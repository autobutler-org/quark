import 'package:material_ui/material_ui.dart';

import '../models/grantable_app.dart';
import '../theme/quark_tokens.dart';

/// Switches for each app in [availableApps], together with a one-line
/// explanation of what turning an app off means (#4118).
///
/// The selection belongs to the caller: [selected] in, [onChanged] out with
/// the whole new set. Turning every app off is allowed. Passing null for
/// [onChanged] disables every switch while a request is in flight.
///
/// Key prefixes, where `<prefix>` is [keyPrefix]:
/// `<prefix>_explanation` on the explanation line, and `<prefix>_<appId>` on
/// each app's switch row (such as `account_apps_files`).
///
/// ```dart
/// AccountAppsPicker(
///   selected: selectedApps,
///   onChanged: (apps) => setState(() => selectedApps = apps),
/// );
/// ```
class AccountAppsPicker extends StatelessWidget {
  /// Creates a picker showing [selected].
  const AccountAppsPicker({
    required this.selected,
    this.onChanged,
    this.availableApps = GrantableApp.all,
    this.keyPrefix = 'account_apps',
    super.key,
  });

  /// Currently granted apps.
  final Set<GrantableApp> selected;

  /// Called with the whole new set whenever a switch changes. Null disables
  /// every switch.
  final ValueChanged<Set<GrantableApp>>? onChanged;

  /// Apps the Quark can grant, which get a switch. Defaults to every app; an
  /// older Quark knows fewer.
  final Set<GrantableApp> availableApps;

  /// Prefix for every widget key in the picker so dialogs on the same screen
  /// stay distinct.
  final String keyPrefix;

  /// Plain-language note explaining what turning an app off does.
  static const String explanation =
      "They won't see apps that are turned off, and a Chat-only account "
      "can't save a chat file onto the Quark.";

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onChanged = this.onChanged;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          explanation,
          key: ValueKey('${keyPrefix}_explanation'),
          style: TextStyle(color: tokens.mutedForeground),
        ),
        SizedBox(height: tokens.spacingXs),
        for (final app in GrantableApp.values.where(availableApps.contains))
          SwitchListTile(
            key: ValueKey('${keyPrefix}_${app.id}'),
            contentPadding: EdgeInsets.zero,
            secondary: Icon(app.icon),
            title: Text(app.label),
            value: selected.contains(app),
            onChanged: onChanged == null
                ? null
                : (enabled) {
                    final next = {...selected};
                    if (enabled) {
                      next.add(app);
                    } else {
                      next.remove(app);
                    }
                    onChanged(Set.unmodifiable(next));
                  },
          ),
      ],
    );
  }
}
