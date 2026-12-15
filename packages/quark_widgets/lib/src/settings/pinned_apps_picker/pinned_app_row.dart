import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/grantable_app.dart';
import '../../theme/quark_tokens.dart';

/// One app row inside `PinnedAppsPicker`: either an unpinned switch row or a
/// pinned row with a drag handle, accessible move-up/move-down buttons, and a
/// pin switch.
///
/// On narrow viewports or large text scales, the reorder buttons move to a
/// second right-aligned row so neither labels nor controls wrap into an
/// overflow.
///
/// A part of `PinnedAppsPicker`, which supplies its keys, and tested through
/// it.
class PinnedAppRow extends StatelessWidget {
  /// Creates a row for [app].
  const PinnedAppRow({
    required this.app,
    required this.pinned,
    required this.index,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.enabled,
    required this.keyPrefix,
    this.onToggle,
    this.onMoveUp,
    this.onMoveDown,
    super.key,
  });

  /// The app shown by this row.
  final GrantableApp app;

  /// Whether [app] is currently pinned.
  final bool pinned;

  /// Position of [app] within the pinned list when [pinned] is true.
  final int index;

  /// Whether [app] can move earlier in pin order.
  final bool canMoveUp;

  /// Whether [app] can move later in pin order.
  final bool canMoveDown;

  /// Whether interactions are enabled.
  final bool enabled;

  /// Prefix used to build deterministic widget keys on controls.
  final String keyPrefix;

  /// Called when the pin switch changes.
  final ValueChanged<bool>? onToggle;

  /// Called when the Move up button is tapped.
  final VoidCallback? onMoveUp;

  /// Called when the Move down button is tapped.
  final VoidCallback? onMoveDown;

  @override
  Widget build(BuildContext context) {
    if (!pinned) {
      return SwitchListTile(
        key: ValueKey('${keyPrefix}_${app.id}'),
        contentPadding: EdgeInsets.zero,
        secondary: Icon(app.icon),
        title: Text(app.label),
        value: false,
        onChanged: enabled ? onToggle : null,
      );
    }

    final tokens = QuarkTokens.of(context);
    final canReorder = canMoveUp || canMoveDown;
    final upButton = IconButton(
      key: ValueKey('${keyPrefix}_up_${app.id}'),
      tooltip: 'Move ${app.label} up',
      icon: const Icon(QuarkIcons.arrow_upward_rounded),
      onPressed: enabled && canMoveUp ? onMoveUp : null,
    );
    final downButton = IconButton(
      key: ValueKey('${keyPrefix}_down_${app.id}'),
      tooltip: 'Move ${app.label} down',
      icon: const Icon(QuarkIcons.arrow_downward_rounded),
      onPressed: enabled && canMoveDown ? onMoveDown : null,
    );
    final toggle = Semantics(
      label: 'Pin ${app.label}',
      child: Switch(
        key: ValueKey('${keyPrefix}_${app.id}'),
        value: true,
        onChanged: enabled ? (value) => onToggle?.call(value) : null,
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final largeText = MediaQuery.textScalerOf(context).scale(16) > 20;
        final splitControls =
            canReorder && (constraints.maxWidth < 360 || largeText);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Row(
                children: [
                  if (canReorder)
                    ExcludeSemantics(
                      child: ReorderableDragStartListener(
                        index: index,
                        enabled: enabled,
                        child: Tooltip(
                          message: 'Drag to reorder ${app.label}',
                          child: Padding(
                            padding: EdgeInsetsDirectional.only(
                              end: tokens.spacingSm,
                            ),
                            child: Icon(
                              QuarkIcons.custom_order,
                              color: tokens.mutedForeground,
                            ),
                          ),
                        ),
                      ),
                    ),
                  Icon(app.icon),
                  SizedBox(width: tokens.spacingMd),
                  Expanded(child: Text(app.label)),
                  if (canReorder && !splitControls) ...[upButton, downButton],
                  toggle,
                ],
              ),
            ),
            if (splitControls)
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [upButton, downButton],
              ),
          ],
        );
      },
    );
  }
}
