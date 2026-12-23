import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../quark_chrome.dart';
import '../quark_drawer.dart';

/// One list of app rows in `QuarkDrawer`, as a sliver: the apps on top, or
/// the ones under "More apps".
///
/// With [onReorder] and two or more [sections], holding a row lifts it, with
/// a tap of haptic feedback, and dragging moves it within this list (#5264).
/// A screen reader gets actions to move each row instead.
///
/// A part of `QuarkDrawer`, with no keys of its own, and tested through it.
class QuarkDrawerAppRows extends StatelessWidget {
  /// Creates the rows for [sections], in order.
  const QuarkDrawerAppRows({
    required this.sections,
    required this.rowBuilder,
    this.onReorder,
    super.key,
  });

  /// The apps to list.
  final List<QuarkDrawerSection> sections;

  /// Builds the keyed row for a section. `dragIndex` is its place in the list
  /// when it can be dragged, and null when it cannot.
  final Widget Function(QuarkDrawerSection section, int? dragIndex) rowBuilder;

  /// Called with every one of [sections] in the order a move left them. Null
  /// keeps the rows where they are.
  final ValueChanged<List<QuarkDrawerSection>>? onReorder;

  @override
  Widget build(BuildContext context) {
    final onReorder = this.onReorder;
    if (onReorder == null || sections.length < 2) {
      return SliverList.list(
        children: [for (final section in sections) rowBuilder(section, null)],
      );
    }
    final tokens = QuarkTokens.of(context);
    return SliverReorderableList(
      itemCount: sections.length,
      itemBuilder: (context, index) => rowBuilder(sections[index], index),
      onReorderStart: (_) => HapticFeedback.mediumImpact(),
      onReorderItem: (from, to) {
        final next = [...sections];
        next.insert(to, next.removeAt(from));
        onReorder(List.unmodifiable(next));
      },
      // The lifted row is drawn in the overlay, outside the drawer's chrome.
      proxyDecorator: (child, _, _) => QuarkChrome(
        child: Material(color: tokens.chrome, elevation: 6, child: child),
      ),
    );
  }
}
