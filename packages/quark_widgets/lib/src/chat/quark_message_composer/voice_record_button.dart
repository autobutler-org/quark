import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The microphone that takes Send's place in an empty `QuarkMessageComposer`
/// (#5837).
///
/// A tap, a click, Enter or a screen reader's activate fires [onTap]. A
/// finger held down fires [onHoldStart] after [holdAfter], then one of:
/// [onHoldCancel] once it slides [cancelDistance] towards the start of the
/// line, [onHoldLock] once it slides up [lockDistance] or the system takes
/// the touch away, and [onHoldEnd] when it lifts. Nothing fires after that
/// one until the next press.
///
/// A part of `QuarkMessageComposer`, tested through it. It has to stay
/// mounted while it is held, or the finger's release is lost.
///
/// Key: `message_composer_record` on the button.
///
/// ```dart
/// VoiceRecordButton(
///   onTap: start,
///   onHoldStart: start,
///   onHoldEnd: send,
///   onHoldCancel: discard,
///   onHoldLock: keepGoing,
/// )
/// ```
class VoiceRecordButton extends StatefulWidget {
  /// Creates the microphone button.
  const VoiceRecordButton({
    required this.onTap,
    required this.onHoldStart,
    required this.onHoldEnd,
    required this.onHoldCancel,
    required this.onHoldLock,
    this.size = 48,
    super.key,
  });

  /// Starts recording hands-free.
  final VoidCallback onTap;

  /// Starts recording under a finger.
  final VoidCallback onHoldStart;

  /// The finger lifted where it was.
  final VoidCallback onHoldEnd;

  /// The finger slid away.
  final VoidCallback onHoldCancel;

  /// The finger slid up, or the system took the touch away.
  final VoidCallback onHoldLock;

  /// The button's width and height.
  final double size;

  /// How long a finger rests before it counts as holding. Short, so the
  /// first word is not lost.
  static const Duration holdAfter = Duration(milliseconds: 150);

  /// How far a finger slides away to cancel.
  static const double cancelDistance = 80;

  /// How far a finger slides up to carry on hands-free.
  static const double lockDistance = 64;

  @override
  State<VoiceRecordButton> createState() => _VoiceRecordButtonState();
}

class _VoiceRecordButtonState extends State<VoiceRecordButton> {
  bool _held = false;

  void _finish(VoidCallback outcome) {
    if (!_held) return;
    setState(() => _held = false);
    outcome();
  }

  void _onMove(LongPressMoveUpdateDetails details) {
    final slid = details.offsetFromOrigin;
    final away = Directionality.of(context) == TextDirection.ltr
        ? -slid.dx
        : slid.dx;
    if (away >= VoiceRecordButton.cancelDistance) {
      _finish(widget.onHoldCancel);
    } else if (-slid.dy >= VoiceRecordButton.lockDistance) {
      _finish(widget.onHoldLock);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Listener(
      // The recognizer says nothing when an accepted press is canceled.
      onPointerCancel: (_) => _finish(widget.onHoldLock),
      child: RawGestureDetector(
        // A screen reader gets the button's own tap.
        excludeFromSemantics: true,
        gestures: {
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(
                  duration: VoiceRecordButton.holdAfter,
                  supportedDevices: const {
                    PointerDeviceKind.touch,
                    PointerDeviceKind.stylus,
                  },
                ),
                (recognizer) => recognizer
                  ..onLongPressStart = (_) {
                    setState(() => _held = true);
                    widget.onHoldStart();
                  }
                  ..onLongPressMoveUpdate = _onMove
                  ..onLongPressEnd = (_) => _finish(widget.onHoldEnd),
              ),
        },
        child: IconButton.filled(
          key: const ValueKey('message_composer_record'),
          tooltip: 'Record a voice message',
          icon: const Icon(QuarkIcons.mic),
          style: ButtonStyle(
            fixedSize: WidgetStatePropertyAll(Size.square(widget.size)),
            foregroundColor: WidgetStatePropertyAll(tokens.primaryForeground),
            backgroundColor: _held
                ? WidgetStatePropertyAll(tokens.error)
                : null,
          ),
          onPressed: widget.onTap,
        ),
      ),
    );
  }
}
