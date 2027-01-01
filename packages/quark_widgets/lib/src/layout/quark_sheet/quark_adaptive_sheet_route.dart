import 'package:material_ui/material_ui.dart';

import 'quark_adaptive_sheet.dart';

/// Modal [PopupRoute] for `showQuarkSheet(sidePanelOnWide: true)` that keeps a
/// single route and subtree alive when the viewport crosses
/// `QuarkAppBar.compactBreakpoint` (#6045).
class QuarkAdaptiveSheetRoute<T> extends PopupRoute<T> {
  /// Creates an adaptive sheet route around [builder].
  QuarkAdaptiveSheetRoute({
    required this.title,
    required this.scrollable,
    required this.builder,
    required this.barrierLabel,
    this.capturedThemes,
    super.settings,
  });

  /// Title shown in the sheet header.
  final String title;

  /// Whether the sheet wraps its body in a scroll view.
  final bool scrollable;

  /// Builds the sheet content.
  final WidgetBuilder builder;

  /// Themes captured between the caller and the target [Navigator].
  final CapturedThemes? capturedThemes;

  AnimationController? _animationController;

  @override
  bool get barrierDismissible => true;

  @override
  final String? barrierLabel;

  @override
  Color get barrierColor => Colors.black54;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 250);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 200);

  @override
  AnimationController createAnimationController() => _animationController ??=
      BottomSheet.createAnimationController(navigator!);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final page = QuarkAdaptiveSheet(
      title: title,
      scrollable: scrollable,
      builder: builder,
      animation: animation,
      animationController: _animationController!,
      isCurrentRoute: () => isCurrent,
    );
    return capturedThemes?.wrap(page) ?? page;
  }
}
