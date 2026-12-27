import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/photo_timeline_month.dart';
import '../theme/quark_tokens.dart';
import 'photo_timeline_scrubber/photo_timeline_index.dart';
import 'photo_timeline_scrubber/photo_timeline_scrubber_label.dart';

/// A thin track down the right edge of a photo grid with a mark for every
/// year, whose thumb jumps straight to any point in the library (#4173).
///
/// The track is spaced by how many photos each month holds, not by calendar
/// time, so a busy year gets more of it. [months] is the library's whole
/// timeline in grid order, loaded or not, so the thumb can reach a month
/// whose photos have not arrived yet: the scrubber reports a photo index,
/// and the caller loads the page that holds it.
///
/// [value] is the index, across the whole timeline, of the photo at the top
/// of the view, which places the thumb while nothing drags it. A drag calls
/// [onChangeStart], then [onChanged] with the photo under the thumb each time
/// that changes, then [onChangeEnd]. While it lasts the thumb follows the
/// finger rather than [value], and a card beside it names the month under
/// it ("March 2025"); the card is gone when the finger lifts, and never shows
/// while the grid scrolls on its own.
///
/// It is a slider to a keyboard and a screen reader. Focused, the arrow and
/// page keys move it a month at a time and Home and End to either end, each
/// calling [onChanged] with the first photo of the month it lands on. A
/// screen reader hears the month as its value, and increasing it moves on a
/// month in grid order.
///
/// Size it to the grid's height and lay it over the grid's right edge, in a
/// `Stack`. It is [width] wide and paints the card to its left, outside its
/// own bounds. With no photos it draws nothing.
///
/// Keys: `photo_timeline_scrubber` on the track, `photo_timeline_scrubber_thumb`
/// on the thumb, `photo_timeline_scrubber_label` on the month card,
/// `photo_timeline_scrubber_year_<year>` on each year mark's text.
///
/// ```dart
/// Stack(
///   children: [
///     grid,
///     Positioned(
///       top: 0,
///       right: 0,
///       bottom: 0,
///       child: PhotoTimelineScrubber(
///         months: controller.timeline,
///         value: controller.topPhotoIndex,
///         onChanged: controller.jumpToPhoto,
///       ),
///     ),
///   ],
/// );
/// ```
class PhotoTimelineScrubber extends StatefulWidget {
  /// Creates a scrubber over [months].
  const PhotoTimelineScrubber({
    required this.months,
    required this.value,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
    super.key,
  });

  /// How wide the scrubber is: the track, its year marks and room for a
  /// finger.
  static const double width = 48;

  /// The library's months in grid order, with how many photos each holds.
  final List<PhotoTimelineMonth> months;

  /// The index, across all of [months], of the photo at the top of the view.
  final int value;

  /// Called with the index, across all of [months], of the photo the thumb
  /// was moved to.
  final ValueChanged<int> onChanged;

  /// Called when a drag of the thumb starts, before its first [onChanged].
  final VoidCallback? onChangeStart;

  /// Called when the finger dragging the thumb lifts.
  final VoidCallback? onChangeEnd;

  @override
  State<PhotoTimelineScrubber> createState() => _PhotoTimelineScrubberState();
}

class _PhotoTimelineScrubberState extends State<PhotoTimelineScrubber> {
  static const double _thumbHeight = 36;
  static const double _thumbWidth = 6;
  static const double _trackInset = 14;
  static const double _minYearLabelGap = 16;

  late PhotoTimelineIndex _index = PhotoTimelineIndex(widget.months);
  final FocusNode _focus = FocusNode(debugLabel: 'PhotoTimelineScrubber');

  /// Where the finger has the thumb, from 0 to 1, or null with no drag.
  double? _dragFraction;
  int? _lastReported;
  bool _focused = false;

  @override
  void didUpdateWidget(PhotoTimelineScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.months, widget.months)) {
      _index = PhotoTimelineIndex(widget.months);
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  double _fractionAt(double y, double height) {
    final span = height - _thumbHeight;
    return span <= 0 ? 0 : ((y - _thumbHeight / 2) / span).clamp(0.0, 1.0);
  }

  void _drag(double y, double height) {
    final fraction = _fractionAt(y, height);
    setState(() => _dragFraction = fraction);
    final photo = _index.photoAt(fraction);
    if (photo == _lastReported) return;
    _lastReported = photo;
    widget.onChanged(photo);
  }

  void _endDrag() {
    setState(() {
      _dragFraction = null;
      _lastReported = null;
    });
    widget.onChangeEnd?.call();
  }

  /// The timeline month the thumb is on.
  int get _currentMonth => _dragFraction == null
      ? _index.monthAt(widget.value)
      : _index.monthAt(_index.photoAt(_dragFraction!));

  void _moveToMonth(int month) {
    final target = month.clamp(0, _index.months.length - 1);
    widget.onChanged(_index.starts[target]);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final month = _currentMonth;
    final target = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown ||
      LogicalKeyboardKey.arrowRight ||
      LogicalKeyboardKey.pageDown => month + 1,
      LogicalKeyboardKey.arrowUp ||
      LogicalKeyboardKey.arrowLeft ||
      LogicalKeyboardKey.pageUp => month - 1,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => _index.months.length - 1,
      _ => null,
    };
    if (target == null) return KeyEventResult.ignored;
    _moveToMonth(target);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (_index.total == 0) {
      return const SizedBox(width: PhotoTimelineScrubber.width);
    }
    final tokens = QuarkTokens.of(context);
    final months = _index.months;
    final month = _currentMonth;
    final dragging = _dragFraction != null;
    final fraction = _dragFraction ?? _index.fractionOf(widget.value);
    const trackRight = _trackInset - _thumbWidth / 2;

    return Semantics(
      slider: true,
      label: 'Timeline',
      value: months[month].label,
      increasedValue: month + 1 < months.length
          ? months[month + 1].label
          : null,
      decreasedValue: month > 0 ? months[month - 1].label : null,
      onIncrease: month + 1 < months.length
          ? () => _moveToMonth(month + 1)
          : null,
      onDecrease: month > 0 ? () => _moveToMonth(month - 1) : null,
      child: Focus(
        focusNode: _focus,
        onKeyEvent: _onKey,
        onFocusChange: (focused) => setState(() => _focused = focused),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final height = constraints.maxHeight;
            final span = height - _thumbHeight;
            double centerOf(double f) => _thumbHeight / 2 + f * span;
            final thumbCenter = centerOf(fraction);

            // A year's text shows only where it clears the one above it;
            // its tick shows regardless.
            final marks = <Widget>[];
            final seenYears = <int, int>{};
            double? lastLabel;
            for (final (:year, :start) in _index.yearStarts) {
              final y = centerOf(_index.fractionOf(start));
              final showLabel =
                  lastLabel == null || y - lastLabel >= _minYearLabelGap;
              if (showLabel) lastLabel = y;
              marks.add(
                Positioned(
                  top: y - 0.5,
                  right: _trackInset - 1,
                  child: Container(
                    width: 6,
                    height: 1,
                    color: tokens.mutedForeground,
                  ),
                ),
              );
              if (showLabel) {
                final occurrence = seenYears.update(
                  year,
                  (n) => n + 1,
                  ifAbsent: () => 0,
                );
                marks.add(
                  Positioned(
                    top: y,
                    right: _trackInset + 8,
                    child: FractionalTranslation(
                      translation: const Offset(0, -0.5),
                      child: ExcludeSemantics(
                        child: Text(
                          '$year',
                          key: ValueKey(
                            occurrence == 0
                                ? 'photo_timeline_scrubber_year_$year'
                                : 'photo_timeline_scrubber_year_${year}_$occurrence',
                          ),
                          style: TextStyle(
                            fontSize: 10,
                            height: 1,
                            color: tokens.mutedForeground,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }
            }

            return MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: const ValueKey('photo_timeline_scrubber'),
                behavior: HitTestBehavior.opaque,
                // The slider's own increase and decrease are its semantics;
                // a drag offered as scrolling would read as a list.
                excludeFromSemantics: true,
                onVerticalDragStart: (details) {
                  _focus.requestFocus();
                  widget.onChangeStart?.call();
                  _drag(details.localPosition.dy, height);
                },
                onVerticalDragUpdate: (details) =>
                    _drag(details.localPosition.dy, height),
                onVerticalDragEnd: (_) => _endDrag(),
                onVerticalDragCancel: () {
                  if (dragging) _endDrag();
                },
                child: SizedBox(
                  width: PhotoTimelineScrubber.width,
                  height: height,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        top: _thumbHeight / 2,
                        bottom: _thumbHeight / 2,
                        right: _trackInset - 1,
                        child: Container(width: 2, color: tokens.border),
                      ),
                      ...marks,
                      Positioned(
                        top: thumbCenter - _thumbHeight / 2,
                        right: trackRight,
                        child: Container(
                          key: const ValueKey('photo_timeline_scrubber_thumb'),
                          width: _thumbWidth,
                          height: _thumbHeight,
                          decoration: BoxDecoration(
                            color: tokens.primary,
                            borderRadius: BorderRadius.circular(_thumbWidth),
                            border: _focused
                                ? Border.all(
                                    color: tokens.focus,
                                    width: tokens.focusRingWidth,
                                    strokeAlign: BorderSide.strokeAlignOutside,
                                  )
                                : null,
                          ),
                        ),
                      ),
                      if (dragging)
                        Positioned(
                          top: thumbCenter,
                          right: _trackInset + _thumbWidth + tokens.spacingSm,
                          child: FractionalTranslation(
                            translation: const Offset(0, -0.5),
                            child: PhotoTimelineScrubberLabel(
                              key: const ValueKey(
                                'photo_timeline_scrubber_label',
                              ),
                              text: months[month].label,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
