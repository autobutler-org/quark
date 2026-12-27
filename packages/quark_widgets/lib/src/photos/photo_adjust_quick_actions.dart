import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/photo_adjustments.dart';
import '../models/photo_tone_channels.dart';
import '../theme/quark_tokens.dart';
import '../core/quark_loader.dart';

/// The photo editor's time-savers (#4197): **Auto**, a toggle that sets the
/// levels from the photo's own histogram, and **Copy edits** and
/// **Paste edits**, which carry the adjustments to another photo.
///
/// Everything is the caller's. [autoOn] says whether Auto's levels are what
/// the photo shows, and [onAuto] is pressed to turn it on or off;
/// [autoLoading] shows a loader on the chip while the levels are chosen.
/// While Auto is on, [autoValues] are the levels it chose, written out under
/// the row so the person sees what moved: each channel's black and white
/// point from 0 to 255 and its gamma, as the Levels panel shows them. A null
/// callback renders its action disabled.
///
/// Key prefixes: `photo_adjust_auto`, `photo_adjust_auto_values`,
/// `photo_adjust_copy_edits` and `photo_adjust_paste_edits`.
///
/// ```dart
/// PhotoAdjustQuickActions(
///   autoOn: controller.isAutoOn,
///   autoLoading: controller.isAutoLoading,
///   autoValues: controller.autoValues,
///   onAuto: toggleAuto,
///   onCopy: controller.canCopyEdits ? controller.copyEdits : null,
///   onPaste: controller.canPasteEdits ? controller.pasteEdits : null,
/// );
/// ```
class PhotoAdjustQuickActions extends StatelessWidget {
  /// Creates the row.
  const PhotoAdjustQuickActions({
    required this.autoOn,
    required this.onAuto,
    required this.onCopy,
    required this.onPaste,
    this.autoLoading = false,
    this.autoValues,
    super.key,
  });

  /// Whether Auto's levels are what the photo shows.
  final bool autoOn;

  /// Whether Auto's levels are being chosen.
  final bool autoLoading;

  /// The levels Auto chose, shown while [autoOn]; null shows none.
  final PhotoAdjustments? autoValues;

  /// Turns Auto on, or off when [autoOn]. Null disables it.
  final VoidCallback? onAuto;

  /// Copies the adjustments as they stand. Null disables it.
  final VoidCallback? onCopy;

  /// Applies the copied adjustments. Null disables it.
  final VoidCallback? onPaste;

  /// The levels Auto chose, in words: "RGB black 20, white 191, gamma
  /// 1.22 · Red gamma 1.13", each channel's own values that are set.
  static String describe(PhotoAdjustments values) {
    final parts = <String>[];
    for (final channel in PhotoChannel.values) {
      final level = values.level(channel);
      if (level.isIdentity) continue;
      final moved = [
        if (level.black != 0) 'black ${(level.black * 255).round()}',
        if (level.white != 1) 'white ${(level.white * 255).round()}',
        if (level.gamma != 1) 'gamma ${level.gamma.toStringAsFixed(2)}',
      ];
      parts.add('${channel.label} ${moved.join(', ')}');
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final values = autoOn ? autoValues : null;
    final description = values == null ? '' : describe(values);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: tokens.spacingSm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Tooltip(
                message: autoOn
                    ? 'Put back the levels Auto replaced'
                    : 'Set the levels from this photo',
                child: FilterChip(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: const ValueKey('photo_adjust_auto'),
                  avatar: autoLoading
                      ? const QuarkLoader(size: 16)
                      : const Icon(QuarkIcons.auto_fix, size: 18),
                  label: const Text('Auto'),
                  selected: autoOn,
                  showCheckmark: false,
                  onSelected: onAuto == null || autoLoading
                      ? null
                      : (_) => onAuto!(),
                ),
              ),
              TextButton.icon(
                key: const ValueKey('photo_adjust_copy_edits'),
                onPressed: onCopy,
                icon: const Icon(QuarkIcons.content_copy, size: 18),
                label: const Text('Copy edits'),
              ),
              TextButton.icon(
                key: const ValueKey('photo_adjust_paste_edits'),
                onPressed: onPaste,
                icon: const Icon(QuarkIcons.content_paste, size: 18),
                label: const Text('Paste edits'),
              ),
            ],
          ),
          if (description.isNotEmpty)
            Text(
              'Auto set $description',
              key: const ValueKey('photo_adjust_auto_values'),
              style: theme.textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}
