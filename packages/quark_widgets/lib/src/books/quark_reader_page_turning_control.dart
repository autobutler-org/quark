import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/book_page_animation.dart';
import '../models/book_reading_mode.dart';
import '../models/reader_rotation_lock.dart';
import '../models/reader_tap_layout.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_view.dart';
import 'quark_reader_layout_section/reader_layout_choice_group.dart';
import 'quark_reader_page_turning_control/reader_tap_area_diagram.dart';

/// The "Page turning" section in a book reader's "Text and page" panel
/// (#4864, #4915).
///
/// From the top, each row shown only when its callback is given:
///
/// - **Read in** Pages or Scrolling ([onModeChanged]).
/// - In pages only: **Page animation** Slide, Fade or None
///   ([onAnimationChanged]). With [reducedMotion] the choice shows None and
///   cannot be changed, and a line says the device asked for less motion.
/// - In pages only: **Tap areas** Standard, Forward on both sides or
///   Left-handed ([onTapLayoutChanged]), with a small drawing of the page's
///   areas for the current choice, each side [tapEdgeFraction] of the width.
/// - In pages only: **Volume buttons turn pages** ([onVolumeKeysChanged]);
///   the caller leaves it out where the device has none to give.
/// - **Keep the screen on** ([onKeepScreenOnChanged]), explained by
///   [keepScreenOnHint].
/// - **Screen direction**: follow the device, upright or sideways
///   ([onRotationLockChanged]), for phones and tablets.
/// - Hands-free reading (auto page turn in pages, auto-scroll in scrolling):
///   a start or stop button and whether to stop at the end of each chapter.
///
/// It holds no state of its own: every value comes from the caller and every
/// choice reports back through its callback.
///
/// Keys: `reader_mode_<paged|scrolling>`,
/// `reader_page_animation_<slide|fade|none>`,
/// `reader_page_animation_reduced_note`,
/// `reader_tap_layout_<standard|forwardAnywhere|leftHanded>`,
/// `reader_tap_diagram` and `reader_tap_diagram_<left|center|right>`,
/// `reader_tap_back_hint`, `reader_volume_keys`, `reader_keep_screen_on`,
/// `reader_rotation_<followDevice|portrait|landscape>`,
/// `reader_auto_advance_toggle` on the start/stop button and
/// `reader_stop_at_chapter_end` on the chapter-end switch.
///
/// ```dart
/// QuarkReaderPageTurningControl(
///   active: controller.autoAdvanceActive,
///   stopAtChapterEnd: settings.stopAtChapterEnd,
///   mode: controller.readingMode,
///   onModeChanged: controller.setReadingMode,
///   animation: settings.pageAnimation,
///   reducedMotion: reduceMotionOf(context),
///   onAnimationChanged: controller.setPageAnimation,
///   tapLayout: settings.tapLayout,
///   onTapLayoutChanged: controller.setTapLayout,
///   keepScreenOn: settings.keepScreenOn,
///   onKeepScreenOnChanged: controller.setKeepScreenOn,
///   wordsPerMinute: controller.autoAdvanceWpm,
///   onToggleAutoAdvance: controller.toggleAutoAdvance,
///   onStopAtChapterEndChanged: controller.setStopAtChapterEnd,
/// );
/// ```
class QuarkReaderPageTurningControl extends StatelessWidget {
  /// Creates the "Page turning" section of the reader settings panel.
  const QuarkReaderPageTurningControl({
    required this.active,
    required this.stopAtChapterEnd,
    required this.onToggleAutoAdvance,
    required this.onStopAtChapterEndChanged,
    this.mode = BookReadingMode.paged,
    this.onModeChanged,
    this.animation = BookPageAnimation.slide,
    this.reducedMotion = false,
    this.onAnimationChanged,
    this.tapLayout = ReaderTapLayout.standard,
    this.tapEdgeFraction = QuarkBookView.defaultTapEdgeFraction,
    this.onTapLayoutChanged,
    this.volumeKeysTurnPages = false,
    this.onVolumeKeysChanged,
    this.keepScreenOn = true,
    this.keepScreenOnHint = defaultKeepScreenOnHint,
    this.onKeepScreenOnChanged,
    this.rotationLock = ReaderRotationLock.followDevice,
    this.onRotationLockChanged,
    this.wordsPerMinute,
    this.label = 'Page turning',
    super.key,
  });

  /// The line under **Keep the screen on** unless the caller gives its own.
  static const String defaultKeepScreenOnHint =
      'The screen stays on while you read, and turns off by itself when you '
      'stop turning pages.';

  /// Minimum height of the start/stop button, clearing the 48dp touch
  /// guideline.
  static const double minButtonHeight = 48;

  /// Whether hands-free auto-advance is currently running or paused.
  final bool active;

  /// Whether auto-advance stops automatically when the current chapter ends.
  final bool stopAtChapterEnd;

  /// Whether the reader is currently in paged or scrolling mode.
  final BookReadingMode mode;

  /// Called with Pages or Scrolling when picked; null leaves the row out.
  final ValueChanged<BookReadingMode>? onModeChanged;

  /// How pages move when they turn.
  final BookPageAnimation animation;

  /// Whether the device asks for less motion, which makes the animation None
  /// whatever is picked.
  final bool reducedMotion;

  /// Called with the animation picked; null leaves the row out.
  final ValueChanged<BookPageAnimation>? onAnimationChanged;

  /// Which way a tap on each side of the page turns it.
  final ReaderTapLayout tapLayout;

  /// The share of the width each side tap area takes, as drawn.
  final double tapEdgeFraction;

  /// Called with the tap areas picked; null leaves the row out.
  final ValueChanged<ReaderTapLayout>? onTapLayoutChanged;

  /// Whether the volume buttons turn pages.
  final bool volumeKeysTurnPages;

  /// Called when the volume buttons switch is flipped; null leaves it out, as
  /// on a device whose volume buttons the app cannot use.
  final ValueChanged<bool>? onVolumeKeysChanged;

  /// Whether the screen stays on while reading.
  final bool keepScreenOn;

  /// The line under **Keep the screen on**.
  final String keepScreenOnHint;

  /// Called when the keep-the-screen-on switch is flipped; null leaves it out.
  final ValueChanged<bool>? onKeepScreenOnChanged;

  /// Which way the screen is held while reading.
  final ReaderRotationLock rotationLock;

  /// Called with the screen direction picked; null leaves the row out, as on
  /// a computer.
  final ValueChanged<ReaderRotationLock>? onRotationLockChanged;

  /// Optional current reading speed in words per minute shown beside the
  /// section heading.
  final int? wordsPerMinute;

  /// Called when the reader taps the start or stop button.
  final VoidCallback onToggleAutoAdvance;

  /// Called when the "Stop at chapter end" switch is flipped.
  final ValueChanged<bool> onStopAtChapterEndChanged;

  /// Heading over the section.
  final String label;

  String get _buttonLabel => switch ((mode, active)) {
    (BookReadingMode.paged, false) => 'Start auto page turn',
    (BookReadingMode.paged, true) => 'Stop auto page turn',
    (BookReadingMode.scrolling, false) => 'Start auto-scroll',
    (BookReadingMode.scrolling, true) => 'Stop auto-scroll',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final buttonStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(
        Size.fromHeight(minButtonHeight),
      ),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
      ),
    );
    final wpm = wordsPerMinute;
    final note = theme.textTheme.bodyMedium?.copyWith(
      color: tokens.mutedForeground,
    );
    final paged = mode == BookReadingMode.paged;
    final onMode = onModeChanged;
    final onAnimation = onAnimationChanged;
    final onTapLayout = onTapLayoutChanged;
    final onVolumeKeys = onVolumeKeysChanged;
    final onKeepScreenOn = onKeepScreenOnChanged;
    final onRotation = onRotationLockChanged;
    final shownAnimation = reducedMotion ? BookPageAnimation.none : animation;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Row(
          spacing: tokens.spacingSm,
          children: [
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (wpm != null)
              Text(
                '$wpm wpm',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.mutedForeground,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        if (onMode != null)
          ReaderLayoutChoiceGroup(
            label: 'Read in',
            choices: [
              for (final (each, name) in const [
                (BookReadingMode.paged, 'Pages'),
                (BookReadingMode.scrolling, 'Scrolling'),
              ])
                ReaderLayoutChoice(
                  buttonKey: ValueKey('reader_mode_${each.name}'),
                  semanticsLabel: name,
                  selected: each == mode,
                  onTap: () => onMode(each),
                  child: Text(name, textAlign: TextAlign.center),
                ),
            ],
          ),
        if (paged && onAnimation != null) ...[
          ReaderLayoutChoiceGroup(
            label: 'Page animation',
            choices: [
              for (final (each, name) in const [
                (BookPageAnimation.slide, 'Slide'),
                (BookPageAnimation.fade, 'Fade'),
                (BookPageAnimation.none, 'None'),
              ])
                ReaderLayoutChoice(
                  buttonKey: ValueKey('reader_page_animation_${each.name}'),
                  semanticsLabel: name,
                  selected: each == shownAnimation,
                  onTap: reducedMotion ? null : () => onAnimation(each),
                  child: Text(name, textAlign: TextAlign.center),
                ),
            ],
          ),
          if (reducedMotion)
            Text(
              'Your device is set to reduce motion, so pages change without '
              'moving.',
              key: const ValueKey('reader_page_animation_reduced_note'),
              style: note,
            ),
        ],
        if (paged && onTapLayout != null) ...[
          ReaderLayoutChoiceGroup(
            label: 'Tap areas',
            choices: [
              for (final (each, name) in const [
                (ReaderTapLayout.standard, 'Standard'),
                (ReaderTapLayout.forwardAnywhere, 'Forward on both sides'),
                (ReaderTapLayout.leftHanded, 'Left-handed'),
              ])
                ReaderLayoutChoice(
                  buttonKey: ValueKey('reader_tap_layout_${each.name}'),
                  semanticsLabel: name,
                  selected: each == tapLayout,
                  onTap: () => onTapLayout(each),
                  child: Text(name, textAlign: TextAlign.center),
                ),
            ],
          ),
          ReaderTapAreaDiagram(
            tapLayout: tapLayout,
            edgeFraction: tapEdgeFraction,
          ),
          if (tapLayout == ReaderTapLayout.forwardAnywhere)
            Text(
              'To go back a page, swipe to the right.',
              key: const ValueKey('reader_tap_back_hint'),
              style: note,
            ),
        ],
        if (paged && onVolumeKeys != null)
          SwitchListTile(
            key: const ValueKey('reader_volume_keys'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Volume buttons turn pages'),
            subtitle: const Text(
              'Volume down goes forward, volume up goes back.',
            ),
            value: volumeKeysTurnPages,
            onChanged: onVolumeKeys,
          ),
        if (onKeepScreenOn != null)
          SwitchListTile(
            key: const ValueKey('reader_keep_screen_on'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Keep the screen on'),
            subtitle: Text(keepScreenOnHint),
            value: keepScreenOn,
            onChanged: onKeepScreenOn,
          ),
        if (onRotation != null)
          ReaderLayoutChoiceGroup(
            label: 'Screen direction',
            choices: [
              for (final (each, name) in const [
                (ReaderRotationLock.followDevice, 'Turn with the device'),
                (ReaderRotationLock.portrait, 'Upright'),
                (ReaderRotationLock.landscape, 'Sideways'),
              ])
                ReaderLayoutChoice(
                  buttonKey: ValueKey('reader_rotation_${each.name}'),
                  semanticsLabel: name,
                  selected: each == rotationLock,
                  onTap: () => onRotation(each),
                  child: Text(name, textAlign: TextAlign.center),
                ),
            ],
          ),
        active
            ? OutlinedButton.icon(
                key: const ValueKey('reader_auto_advance_toggle'),
                style: buttonStyle,
                icon: const Icon(QuarkIcons.stop),
                label: Text(_buttonLabel),
                onPressed: onToggleAutoAdvance,
              )
            : FilledButton.icon(
                key: const ValueKey('reader_auto_advance_toggle'),
                style: buttonStyle,
                icon: const Icon(QuarkIcons.play_arrow),
                label: Text(_buttonLabel),
                onPressed: onToggleAutoAdvance,
              ),
        SwitchListTile(
          key: const ValueKey('reader_stop_at_chapter_end'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Stop at chapter end'),
          subtitle: const Text('Stop moving on its own when a chapter ends.'),
          value: stopAtChapterEnd,
          onChanged: onStopAtChapterEndChanged,
        ),
      ],
    );
  }
}
