import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../../theme/reduce_motion.dart';
import '../quark_app_bar.dart';
import '../quark_display_features.dart';
import '../quark_sheet.dart';

/// The live-adapting frame behind `showQuarkSheet(sidePanelOnWide: true)`.
///
/// Below [QuarkAppBar.compactBreakpoint] wide it presents [builder] inside a
/// swipeable modal [BottomSheet] with a drag handle and
/// [QuarkSheet.maxHeightFactor] height cap. At or above the breakpoint it
/// presents the same [QuarkSheet] subtree as a [QuarkSheet.sidePanelWidth]
/// panel along the end edge without unmounting [builder] (#6045).
///
/// Key prefixes: `quark_sheet_side_panel` on the wide panel, plus
/// [QuarkSheet]'s `quark_sheet_handle` and `quark_sheet_close`.
class QuarkAdaptiveSheet extends StatefulWidget {
  /// Creates an adaptive sheet surface driven by [animation] and
  /// [animationController].
  const QuarkAdaptiveSheet({
    required this.title,
    required this.scrollable,
    required this.builder,
    required this.animation,
    required this.animationController,
    required this.isCurrentRoute,
    super.key,
  });

  /// Title shown in the [QuarkSheet] header.
  final String title;

  /// Whether [QuarkSheet] wraps the body in its own scroll view.
  final bool scrollable;

  /// Builds the sheet body.
  final WidgetBuilder builder;

  /// Route entrance and exit animation.
  final Animation<double> animation;

  /// Controller shared with [BottomSheet] so downward drags track the finger.
  final AnimationController animationController;

  /// Reports whether the hosting route is still topmost before popping on drag.
  final bool Function() isCurrentRoute;

  @override
  State<QuarkAdaptiveSheet> createState() => _QuarkAdaptiveSheetState();
}

class _QuarkAdaptiveSheetState extends State<QuarkAdaptiveSheet>
    with WidgetsBindingObserver {
  final GlobalKey _sheetKey = GlobalKey();
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final features = QuarkDisplayFeatures.of(context);
    final direction = Directionality.of(context);
    final wide =
        MediaQuery.sizeOf(context).width >= QuarkAppBar.compactBreakpoint &&
        !features.hasHorizontalHinge;
    final reduceMotion = reduceMotionOf(context);
    final sheet = QuarkSheet(
      key: _sheetKey,
      title: widget.title,
      onClose: () => Navigator.of(context).pop(),
      scrollable: widget.scrollable,
      handle: !wide,
      heightFactor: wide ? 1 : QuarkSheet.maxHeightFactor,
      child: Builder(builder: widget.builder),
    );

    if (wide) {
      final panel = Material(
        key: const ValueKey('quark_sheet_side_panel'),
        color: tokens.card,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: QuarkSheet.sidePanelWidth,
          ),
          child: SizedBox(
            width: double.infinity,
            height: double.infinity,
            child: SafeArea(
              left: false,
              right: false,
              child: Align(alignment: Alignment.topCenter, child: sheet),
            ),
          ),
        ),
      );
      return features.avoidSubScreen(
        context,
        anchorPoint: features.sidePanelAnchor(direction),
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: reduceMotion
              ? FadeTransition(opacity: widget.animation, child: panel)
              : SlideTransition(
                  position:
                      Tween<Offset>(
                            begin: Offset(
                              direction == TextDirection.rtl ? -1 : 1,
                              0,
                            ),
                            end: Offset.zero,
                          )
                          .chain(CurveTween(curve: Curves.easeOutCubic))
                          .animate(widget.animation),
                  child: panel,
                ),
        ),
      );
    }

    final bottomSheet = BottomSheet(
      animationController: widget.animationController,
      enableDrag: true,
      showDragHandle: false,
      constraints: const BoxConstraints(),
      backgroundColor: tokens.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(tokens.radiusLg),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      onDragStart: (_) => setState(() => _dragging = true),
      onDragEnd: (_, {required isClosing}) => setState(() => _dragging = false),
      onClosing: () {
        if (widget.isCurrentRoute()) {
          Navigator.of(context).pop();
        }
      },
      builder: (_) => SizedBox(width: double.infinity, child: sheet),
    );
    final position = _dragging
        ? Tween<Offset>(
            begin: const Offset(0, 1),
            end: Offset.zero,
          ).animate(widget.animation)
        : Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero)
              .chain(CurveTween(curve: Curves.easeOutCubic))
              .animate(widget.animation);
    return features.avoidSubScreen(
      context,
      anchorPoint: features.bottomSheetAnchor(direction),
      child: SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: reduceMotion
              ? FadeTransition(opacity: widget.animation, child: bottomSheet)
              : SlideTransition(position: position, child: bottomSheet),
        ),
      ),
    );
  }
}
