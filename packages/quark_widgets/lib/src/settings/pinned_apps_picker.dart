import 'package:material_ui/material_ui.dart';

import '../models/grantable_app.dart';
import '../theme/quark_tokens.dart';
import 'pinned_apps_picker/pinned_app_row.dart';

/// Switches and reordering controls for pinning apps to the top of the drawer
/// (#4662).
///
/// Pinned apps in [pinnedApps] (filtered to [availableApps], deduplicated in
/// caller order) appear first and can be reordered by dragging or with the
/// up/down buttons. Unpinned apps from [availableApps] follow in canonical
/// [GrantableApp.values] order. Passing null for [onChanged] disables every
/// switch and reorder control while a save is in flight.
///
/// Key prefixes, where `<prefix>` is [keyPrefix]:
/// `<prefix>_<appId>` on each app's pin switch, `<prefix>_item_<appId>` on
/// each pinned row in the reorderable list, and `<prefix>_up_<appId>` /
/// `<prefix>_down_<appId>` on the move buttons when two or more apps are
/// pinned.
///
/// ```dart
/// PinnedAppsPicker(
///   availableApps: const {GrantableApp.files, GrantableApp.photos, GrantableApp.chat},
///   pinnedApps: pinned,
///   onChanged: (next) => setState(() => pinned = next),
/// );
/// ```
class PinnedAppsPicker extends StatelessWidget {
  /// Creates a picker for [availableApps] showing [pinnedApps] first.
  const PinnedAppsPicker({
    required this.availableApps,
    required this.pinnedApps,
    this.onChanged,
    this.keyPrefix = 'pinned_apps',
    super.key,
  });

  /// Apps the account currently has access to.
  final Set<GrantableApp> availableApps;

  /// Ordered apps currently pinned by the account.
  final List<GrantableApp> pinnedApps;

  /// Called with the updated ordered list of pinned apps. Null disables every
  /// control.
  final ValueChanged<List<GrantableApp>>? onChanged;

  /// Prefix for every widget key in the picker.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onChanged = this.onChanged;
    final enabled = onChanged != null;

    final seen = <GrantableApp>{};
    final pinned = <GrantableApp>[
      for (final app in pinnedApps)
        if (availableApps.contains(app) && seen.add(app)) app,
    ];
    final unpinned = <GrantableApp>[
      for (final app in GrantableApp.values)
        if (availableApps.contains(app) && !seen.contains(app)) app,
    ];

    void swapPinned(int a, int b) {
      if (onChanged == null) return;
      final next = [...pinned];
      final moved = next[a];
      next[a] = next[b];
      next[b] = moved;
      onChanged(List.unmodifiable(next));
    }

    void toggleApp(GrantableApp app, bool pin) {
      if (onChanged == null) return;
      final next = pin
          ? [...pinned, app]
          : [
              for (final item in pinned)
                if (item != app) item,
            ];
      onChanged(List.unmodifiable(next));
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (pinned.isNotEmpty)
          ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: pinned.length,
            onReorderItem: (from, to) {
              if (onChanged == null) return;
              final next = [...pinned];
              next.insert(to, next.removeAt(from));
              onChanged(List.unmodifiable(next));
            },
            itemBuilder: (context, index) {
              final app = pinned[index];
              return PinnedAppRow(
                key: ValueKey('${keyPrefix}_item_${app.id}'),
                app: app,
                pinned: true,
                index: index,
                canMoveUp: index > 0,
                canMoveDown: index < pinned.length - 1,
                enabled: enabled,
                keyPrefix: keyPrefix,
                onToggle: (pin) => toggleApp(app, pin),
                onMoveUp: index > 0 ? () => swapPinned(index, index - 1) : null,
                onMoveDown: index < pinned.length - 1
                    ? () => swapPinned(index, index + 1)
                    : null,
              );
            },
          ),
        if (pinned.isNotEmpty && unpinned.isNotEmpty)
          Divider(height: tokens.spacingMd, color: tokens.border),
        for (final app in unpinned)
          PinnedAppRow(
            app: app,
            pinned: false,
            index: -1,
            canMoveUp: false,
            canMoveDown: false,
            enabled: enabled,
            keyPrefix: keyPrefix,
            onToggle: (pin) => toggleApp(app, pin),
          ),
      ],
    );
  }
}
