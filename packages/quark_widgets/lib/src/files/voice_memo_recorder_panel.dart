import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// Where a voice memo recording is, as [VoiceMemoRecorderPanel] shows it.
enum VoiceMemoRecorderStatus {
  /// Waiting for the microphone: the permission prompt may be up.
  starting,

  /// Recording, with the time so far.
  recording,

  /// Stopped, and the memo is being saved.
  saving,

  /// Recording could not start or the memo could not be saved; the caller's
  /// message says why and what to do.
  blocked,
}

/// The recorder Files shows while a voice memo is made (#4930).
///
/// It draws [status] and nothing else: a [QuarkLoader] while starting or
/// saving; while recording, a steady red dot and the time so far in large
/// figures, with Stop and save and Discard; and when blocked, the caller's
/// [message] with Try again and Close. The dot does not pulse, so there is no
/// motion to reduce: the ticking time is the sign it is listening. The
/// widget never touches the microphone itself; the caller starts, stops and
/// saves when the callbacks fire.
///
/// Keys: `voice_memo_time` on the time, `voice_memo_stop`,
/// `voice_memo_discard`, `voice_memo_retry` and `voice_memo_close`.
///
/// ```dart
/// VoiceMemoRecorderPanel(
///   status: controller.status,
///   elapsed: controller.elapsed,
///   message: controller.message,
///   onStop: save,
///   onCancel: close,
///   onRetry: controller.start,
/// )
/// ```
class VoiceMemoRecorderPanel extends StatelessWidget {
  /// Creates the recorder at [status], [elapsed] into the memo.
  const VoiceMemoRecorderPanel({
    required this.status,
    required this.elapsed,
    required this.onStop,
    required this.onCancel,
    required this.onRetry,
    this.message,
    super.key,
  });

  /// Where the recording is.
  final VoiceMemoRecorderStatus status;

  /// How long the memo has been recording, shown while recording.
  final Duration elapsed;

  /// Why recording stopped short and what to do, shown when blocked.
  final String? message;

  /// Stops recording and saves the memo: Stop and save.
  final VoidCallback onStop;

  /// Throws the recording away, or closes the recorder when blocked:
  /// Discard or Close.
  final VoidCallback onCancel;

  /// Tries again when blocked: Try again.
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final muted = TextStyle(color: tokens.mutedForeground);
    final children = switch (status) {
      VoiceMemoRecorderStatus.starting => [
        const QuarkLoader(),
        Text('Getting the microphone ready…', style: muted),
      ],
      VoiceMemoRecorderStatus.saving => [
        const QuarkLoader(),
        Text('Saving your voice memo…', style: muted),
      ],
      VoiceMemoRecorderStatus.recording => [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacingSm,
          children: [
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: tokens.error,
                shape: BoxShape.circle,
              ),
            ),
            Text('Recording', style: TextStyle(color: tokens.foreground)),
          ],
        ),
        Semantics(
          label: 'Recorded so far',
          value: _spoken(elapsed),
          child: ExcludeSemantics(
            child: Text(
              _clock(elapsed),
              key: const ValueKey('voice_memo_time'),
              style: TextStyle(
                color: tokens.foreground,
                fontSize: 48,
                fontWeight: FontWeight.w300,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
        Text(
          'Tap Stop and save when you are done.',
          textAlign: TextAlign.center,
          style: muted,
        ),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          children: [
            FilledButton.icon(
              key: const ValueKey('voice_memo_stop'),
              onPressed: onStop,
              icon: const Icon(QuarkIcons.stop),
              label: const Text('Stop and save'),
            ),
            TextButton(
              key: const ValueKey('voice_memo_discard'),
              onPressed: onCancel,
              child: const Text('Discard'),
            ),
          ],
        ),
      ],
      VoiceMemoRecorderStatus.blocked => [
        Icon(QuarkIcons.mic, size: 40, color: tokens.mutedForeground),
        if (message != null)
          Text(
            message!,
            textAlign: TextAlign.center,
            style: TextStyle(color: tokens.foreground),
          ),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          children: [
            FilledButton(
              key: const ValueKey('voice_memo_retry'),
              onPressed: onRetry,
              child: const Text('Try again'),
            ),
            TextButton(
              key: const ValueKey('voice_memo_close'),
              onPressed: onCancel,
              child: const Text('Close'),
            ),
          ],
        ),
      ],
    };
    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.spacingLg),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacingMd,
          children: children,
        ),
      ),
    );
  }

  /// [d] as a clock: `0:42`, `12:05`, `1:02:09`.
  static String _clock(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final seconds = two(d.inSeconds % 60);
    if (d.inHours > 0) {
      return '${d.inHours}:${two(d.inMinutes % 60)}:$seconds';
    }
    return '${d.inMinutes}:$seconds';
  }

  /// [d] as a screen reader says it: `1 minute 5 seconds`.
  static String _spoken(Duration d) {
    String unit(int n, String name) => '$n $name${n == 1 ? '' : 's'}';
    final minutes = d.inMinutes;
    final seconds = unit(d.inSeconds % 60, 'second');
    return minutes == 0 ? seconds : '${unit(minutes, 'minute')} $seconds';
  }
}
