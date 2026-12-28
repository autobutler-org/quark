import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../layout/quark_bar_chip.dart';
import '../../models/chat_voice_item.dart';
import '../../models/chat_voice_recording_item.dart';
import '../../theme/quark_tokens.dart';

/// What `QuarkMessageComposer` shows in place of its field while a voice
/// message is recorded (#5837): that it is recording, for how long, and how
/// loud it is.
///
/// Hands-free it starts with Discard. While a finger still holds the
/// microphone ([isHeld]) it says where to slide instead. The dot is steady
/// and the level only follows the microphone, so there is no motion to
/// reduce.
///
/// A part of `QuarkMessageComposer`, tested through it.
///
/// Keys: `message_composer_recording` on the bar,
/// `message_composer_record_time` on the time,
/// `message_composer_record_level` on the level and
/// `message_composer_record_discard` on Discard.
///
/// ```dart
/// VoiceRecordingBar(recording: recording, onDiscard: controller.discard)
/// ```
class VoiceRecordingBar extends StatelessWidget {
  /// Creates the bar for [recording].
  const VoiceRecordingBar({
    required this.recording,
    required this.onDiscard,
    this.isHeld = false,
    super.key,
  });

  /// The recording to show.
  final ChatVoiceRecordingItem recording;

  /// Throws the recording away. Null disables Discard.
  final VoidCallback? onDiscard;

  /// Whether a finger is holding the microphone.
  final bool isHeld;

  /// Said while a finger holds the microphone.
  static const String slideHint =
      'Release to send. Slide away to cancel, up to keep recording.';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final status = recording.isBusy ? 'Getting ready' : 'Recording';
    return ConstrainedBox(
      key: const ValueKey('message_composer_recording'),
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        spacing: tokens.spacingSm,
        children: [
          if (!isHeld)
            QuarkBarChip(
              key: const ValueKey('message_composer_record_discard'),
              icon: QuarkIcons.delete_outline,
              label: 'Discard',
              tooltip: 'Discard the recording',
              onPressed: onDiscard,
            ),
          // Said once when it starts, not again as the time moves on.
          Semantics(
            liveRegion: true,
            label: status,
            child: Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: recording.isBusy ? tokens.border : tokens.error,
                shape: BoxShape.circle,
              ),
            ),
          ),
          Semantics(
            label: 'Recorded so far',
            value: ChatVoiceItem.spoken(recording.elapsed),
            child: ExcludeSemantics(
              child: Text(
                ChatVoiceItem.clock(recording.elapsed),
                key: const ValueKey('message_composer_record_time'),
                style: TextStyle(
                  color: tokens.foreground,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: tokens.spacingXs,
              children: [
                ExcludeSemantics(
                  child: LinearProgressIndicator(
                    key: const ValueKey('message_composer_record_level'),
                    value: recording.level.clamp(0.0, 1.0),
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(3),
                    color: tokens.primary,
                    backgroundColor: tokens.border,
                  ),
                ),
                if (isHeld)
                  Text(
                    slideHint,
                    style: TextStyle(
                      color: tokens.mutedForeground,
                      fontSize: 12,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
