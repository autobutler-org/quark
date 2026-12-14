import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';

/// The card a video player shows near the end of an episode: what plays
/// next, a countdown to it, and buttons to play it now or stay put.
///
/// It runs no clock of its own: the caller passes how much of [countdown]
/// is [remaining], typically the time left in the episode, and plays the
/// next one when that reaches zero unless [onCancel] was called. The
/// countdown bar fills smoothly between updates; under reduced motion
/// (`reduceMotionOf`, followed live) it steps to each new value instead,
/// and the seconds left still say how long there is.
///
/// Key prefixes: `up_next_card` on the card, `up_next_countdown` on the
/// seconds left, `up_next_progress` on the bar, and `up_next_play_now` and
/// `up_next_cancel` on the buttons.
///
/// ```dart
/// UpNextCard(
///   title: 'S1 · E3',
///   subtitle: 'The Return',
///   remaining: const Duration(seconds: 7),
///   countdown: const Duration(seconds: 10),
///   onPlayNow: upNext.playNow,
///   onCancel: upNext.cancel,
/// );
/// ```
class UpNextCard extends StatefulWidget {
  /// Creates the card for the episode named [title].
  const UpNextCard({
    required this.title,
    required this.remaining,
    required this.countdown,
    required this.onPlayNow,
    required this.onCancel,
    this.subtitle,
    super.key,
  });

  /// What plays next, such as the show and its season and episode.
  final String title;

  /// A second line, such as the episode's title. Null shows none.
  final String? subtitle;

  /// How long until the next one plays.
  final Duration remaining;

  /// The countdown's whole length, which [remaining] counts down from.
  final Duration countdown;

  /// Called by Play now.
  final VoidCallback onPlayNow;

  /// Called by Cancel, to stay on this video.
  final VoidCallback onCancel;

  /// How long the bar takes to move to a new value when motion is allowed.
  static const Duration fill = Duration(milliseconds: 500);

  @override
  State<UpNextCard> createState() => _UpNextCardState();
}

class _UpNextCardState extends State<UpNextCard> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAccessibilityFeatures() => setState(() {});

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final total = widget.countdown.inMilliseconds;
    final left = widget.remaining.isNegative ? Duration.zero : widget.remaining;
    final progress = total <= 0
        ? 1.0
        : (1 - left.inMilliseconds / total).clamp(0.0, 1.0);
    final seconds = (left.inMilliseconds / 1000).ceil();
    final subtitle = widget.subtitle;
    final muted = TextStyle(color: tokens.chromeMutedForeground);
    return ConstrainedBox(
      key: const ValueKey('up_next_card'),
      constraints: const BoxConstraints(maxWidth: 360),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.chrome,
          border: Border.all(color: tokens.chromeBorder),
          borderRadius: BorderRadius.circular(tokens.radiusLg),
        ),
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingSm,
            children: [
              Text(
                'Up next',
                style: muted.copyWith(fontWeight: FontWeight.w600),
              ),
              Text(
                widget.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: tokens.chromeForeground,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (subtitle != null && subtitle.isNotEmpty)
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
              TweenAnimationBuilder<double>(
                tween: Tween(end: progress),
                duration: reduceMotionOf(context)
                    ? Duration.zero
                    : UpNextCard.fill,
                builder: (context, value, _) => LinearProgressIndicator(
                  key: const ValueKey('up_next_progress'),
                  value: value,
                  minHeight: 3,
                  color: tokens.chromePrimary,
                  backgroundColor: tokens.chromeBorder,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Text(
                seconds > 0 ? 'Playing in $seconds s' : 'Playing now',
                key: const ValueKey('up_next_countdown'),
                style: muted,
              ),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  TextButton(
                    key: const ValueKey('up_next_cancel'),
                    style: TextButton.styleFrom(
                      foregroundColor: tokens.chromeForeground,
                    ),
                    onPressed: widget.onCancel,
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    key: const ValueKey('up_next_play_now'),
                    onPressed: widget.onPlayNow,
                    child: const Text('Play now'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
