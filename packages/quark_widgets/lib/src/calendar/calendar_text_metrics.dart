import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// How tall one line of [fontSize] text is in [context], at the text size the
/// device asks for.
///
/// The calendar's dense rows (an event chip, a month cell's "+2 more") are a
/// fixed height at the regular text size. They ask this to grow with a large
/// text setting rather than squeeze their line (#4869).
double calendarLineHeight(BuildContext context, double fontSize) =>
    _measure(context, '0', TextStyle(fontSize: fontSize)).height;

/// How wide the widest of [texts] is in [style] in [context], at the text
/// size the device asks for: what a column of them needs so none is cut off.
double calendarTextWidth(
  BuildContext context,
  Iterable<String> texts,
  TextStyle style,
) => texts.fold(
  0,
  (widest, text) => math.max(widest, _measure(context, text, style).width),
);

/// [text] laid out on one line as a `Text` in [context] would lay it out.
Size _measure(BuildContext context, String text, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: DefaultTextStyle.of(context).style.merge(style),
    ),
    textScaler: MediaQuery.textScalerOf(context),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  final size = painter.size;
  painter.dispose();
  return size;
}
