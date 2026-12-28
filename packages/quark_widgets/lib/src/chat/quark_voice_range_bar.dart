import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/chat_voice_item.dart';
import '../theme/quark_tokens.dart';

/// The strip above a message composer while a range of voice messages is
/// picked and saved as one file (#5839): how many there are and how long
/// they are together, "Save to device" and "Save to my files".
///
/// While [isSaving] it shows how far it is instead: a bar filled to
/// [progress], or a full one saying "Finishing" when that is null. Cancel
/// stops the save then, and lets go of the range otherwise; what either
/// means is the caller's. Nothing animates, so there is nothing to reduce
/// for reduced motion.
///
/// Keys: `voice_range` on the strip, `voice_range_device`,
/// `voice_range_files` and `voice_range_cancel` on its buttons, and
/// `voice_range_progress` on the bar.
///
/// ```dart
/// QuarkVoiceRangeBar(
///   count: 14,
///   duration: const Duration(hours: 1, minutes: 5),
///   onSaveToDevice: controller.saveToDevice,
///   onSaveToFiles: controller.saveToFiles,
///   onCancel: controller.close,
/// );
/// ```
class QuarkVoiceRangeBar extends StatelessWidget {
  /// Creates the strip for [count] voice messages, [duration] long together.
  const QuarkVoiceRangeBar({
    required this.count,
    required this.duration,
    required this.onSaveToDevice,
    required this.onCancel,
    this.onSaveToFiles,
    this.isSaving = false,
    this.progress,
    super.key,
  });

  /// How many voice messages are in the range.
  final int count;

  /// How long they are together.
  final Duration duration;

  /// Whether they are being saved.
  final bool isSaving;

  /// How much has been fetched, from 0 to 1, or null once all of it has.
  final double? progress;

  /// Called when "Save to device" is pressed.
  final VoidCallback onSaveToDevice;

  /// Called when "Save to my files" is pressed. Null leaves it out, for an
  /// account without files.
  final VoidCallback? onSaveToFiles;

  /// Called when Cancel is pressed. Null disables it, when it is too late to
  /// stop.
  final VoidCallback? onCancel;

  /// Said while the range is being picked.
  static const String hint =
      'Tap another voice message to end the range there.';

  /// [count] and [duration] in words: `14 voice messages, 1 h 5 min`.
  static String titleFor(int count, Duration duration) =>
      '$count voice message${count == 1 ? '' : 's'}, '
      '${ChatVoiceItem.brief(duration)}';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final progress = this.progress;
    final muted = TextStyle(color: tokens.mutedForeground, fontSize: 12);
    return Container(
      key: const ValueKey('voice_range'),
      decoration: BoxDecoration(
        color: tokens.card,
        border: BorderDirectional(
          start: BorderSide(color: tokens.primary, width: 3),
        ),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingSm,
        vertical: tokens.spacingXs,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacingXs,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              titleFor(count, duration),
              style: TextStyle(
                color: tokens.foreground,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (!isSaving)
            Text(hint, style: muted)
          else ...[
            Text(
              progress == null
                  ? 'Finishing'
                  : 'Saving, ${(progress * 100).floor()}%',
              style: muted,
            ),
            LinearProgressIndicator(
              key: const ValueKey('voice_range_progress'),
              value: progress ?? 1,
              minHeight: 6,
              borderRadius: BorderRadius.circular(3),
              color: tokens.primary,
              backgroundColor: tokens.border,
              semanticsLabel: 'Saving voice messages',
            ),
          ],
          Wrap(
            spacing: tokens.spacingSm,
            children: [
              if (!isSaving) ...[
                TextButton.icon(
                  key: const ValueKey('voice_range_device'),
                  onPressed: onSaveToDevice,
                  icon: const Icon(QuarkIcons.download_outlined, size: 18),
                  label: const Text('Save to device'),
                ),
                if (onSaveToFiles != null)
                  TextButton.icon(
                    key: const ValueKey('voice_range_files'),
                    onPressed: onSaveToFiles,
                    icon: const Icon(QuarkIcons.folder, size: 18),
                    label: const Text('Save to my files'),
                  ),
              ],
              TextButton(
                key: const ValueKey('voice_range_cancel'),
                onPressed: onCancel,
                style: TextButton.styleFrom(
                  foregroundColor: tokens.secondaryForeground,
                ),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
